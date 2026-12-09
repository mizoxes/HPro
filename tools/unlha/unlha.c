/* unlha: extract the members of an LHA archive (level 0 and 1 headers,
 * methods -lh0- stored and -lh5- compressed), such as the shareware
 * Quake's resource.1, a self-extracting archive: the members are found by
 * their headers' method strings, so an SFX stub in front is skipped.
 * C89. Usage: unlha ARCHIVE OUTPUT_DIRECTORY [MEMBER]
 *
 * Each member is written under OUTPUT_DIRECTORY with its name in lower
 * case and DOS backslashes as slashes (the directories must exist); each
 * output's CRC-16 is checked against its header's. With MEMBER, only the
 * member of that name (compared without case) is written.
 *
 * -lh5- is LZSS over an 8 KB window with static Huffman blocks, the
 * decoder of Haruhiko Okumura's ar002 (public domain), which LHA uses:
 * each block a 16-bit count of codes, then the code lengths of the
 * length-length table (NT symbols), of the literal/length table (NC
 * symbols, its lengths themselves coded), and of the position table (NP
 * symbols, a position's bit count less one). */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <ctype.h>

#define DICTIONARY_BITS 13                      /* -lh5-: an 8 KB window */
#define DICTIONARY_SIZE (1U << DICTIONARY_BITS)
#define MAX_MATCH       256
#define THRESHOLD       3                       /* the shortest match */
#define NC              (255 + MAX_MATCH + 2 - THRESHOLD)   /* literals and lengths */
#define NP              (DICTIONARY_BITS + 1)               /* position bit counts */
#define NT              (16 + 3)                            /* code-length codes */
#define CBIT            9                       /* bits of NC's count */
#define PBIT            4                       /* ... of NP's */
#define TBIT            5                       /* ... of NT's */
#define NPT             (NT > NP ? NT : NP)

/* ---- the compressed input, a bit at a time (16 bits buffered) ---- */
static const unsigned char *input;              /* the member's packed bytes */
static unsigned long input_left;
static unsigned int bit_buffer;                 /* the next 16 bits, MSB first */
static unsigned int sub_buffer;                 /* the byte being shifted in */
static int sub_bits;                            /* its bits not yet in bit_buffer */

static unsigned int next_byte(void) {
    if (input_left == 0) return 0;
    input_left--;
    return *input++;
}

static void fill_buffer(int count) {            /* shift `count` bits out of bit_buffer, in from the input */
    bit_buffer = (bit_buffer << count) & 0xFFFFU;
    while (count > sub_bits) {
        count -= sub_bits;
        bit_buffer |= (sub_buffer << count) & 0xFFFFU;
        sub_buffer = next_byte();
        sub_bits = 8;
    }
    sub_bits -= count;
    bit_buffer |= sub_buffer >> sub_bits;
    sub_buffer &= (1U << sub_bits) - 1;
}

static unsigned int get_bits(int count) {
    unsigned int value = bit_buffer >> (16 - count);
    fill_buffer(count);
    return value;
}

/* ---- the Huffman tables ---- */
static unsigned char c_length[NC], pt_length[NPT];
static unsigned short c_table[4096], pt_table[256];
static unsigned short left_child[2 * NC - 1], right_child[2 * NC - 1];
static unsigned int block_left;                 /* codes left in the current block */
static int table_error;

/* a decoding table of `table_bits` bits from the code lengths; longer
 * codes continue in the left/right tree */
static void make_table(int symbols, const unsigned char *lengths, int table_bits, unsigned short *table) {
    unsigned short count[17], weight[17], start[18];
    unsigned short *slot;
    unsigned int i, k, length, next_code, available, mask, jut_bits;
    int symbol;

    for (i = 1; i <= 16; i++) count[i] = 0;
    for (symbol = 0; symbol < symbols; symbol++) count[lengths[symbol]]++;
    start[1] = 0;
    for (i = 1; i <= 16; i++) start[i + 1] = (unsigned short)(start[i] + (count[i] << (16 - i)));
    if (start[17] != 0) { table_error = 1; return; }   /* (the codes must fill 2^16 exactly: wraps to 0) */
    jut_bits = 16 - (unsigned int)table_bits;
    for (i = 1; i <= (unsigned int)table_bits; i++) {
        start[i] = (unsigned short)(start[i] >> jut_bits);
        weight[i] = (unsigned short)(1U << (table_bits - i));
    }
    for (; i <= 16; i++) weight[i] = (unsigned short)(1U << (16 - i));
    i = (unsigned int)(start[table_bits + 1] >> jut_bits);
    if (i != 0) {
        k = 1U << table_bits;
        while (i != k) table[i++] = 0;
    }
    available = (unsigned int)symbols;
    mask = 1U << (15 - table_bits);
    for (symbol = 0; symbol < symbols; symbol++) {
        length = lengths[symbol];
        if (length == 0) continue;
        next_code = start[length] + weight[length];
        if (length <= (unsigned int)table_bits) {
            for (i = start[length]; i < next_code; i++) table[i] = (unsigned short)symbol;
        } else {
            k = start[length];
            slot = &table[k >> jut_bits];
            i = length - (unsigned int)table_bits;
            while (i != 0) {
                if (*slot == 0) {
                    right_child[available] = left_child[available] = 0;
                    *slot = (unsigned short)available++;
                }
                slot = (k & mask) ? &right_child[*slot] : &left_child[*slot];
                k <<= 1;
                i--;
            }
            *slot = (unsigned short)symbol;
        }
        start[length] = (unsigned short)next_code;
    }
}

/* the code lengths of the NT or NP table: 3 bits each, 7 and up in unary;
 * after the `special`th, a 2-bit run of zeros */
static void read_pt_length(int symbols, int count_bits, int special) {
    int i, count;
    unsigned int value, mask;

    count = (int)get_bits(count_bits);
    if (count == 0) {
        value = get_bits(count_bits);
        for (i = 0; i < symbols; i++) pt_length[i] = 0;
        for (i = 0; i < 256; i++) pt_table[i] = (unsigned short)value;
        return;
    }
    i = 0;
    while (i < count && i < NPT) {
        value = bit_buffer >> 13;
        if (value == 7) {
            mask = 1U << 12;
            while (mask & bit_buffer) { mask >>= 1; value++; }
        }
        fill_buffer(value < 7 ? 3 : (int)value - 3);
        pt_length[i++] = (unsigned char)value;
        if (i == special) {
            int zeros = (int)get_bits(2);
            while (--zeros >= 0 && i < NPT) pt_length[i++] = 0;
        }
    }
    while (i < symbols) pt_length[i++] = 0;
    make_table(symbols, pt_length, 8, pt_table);
}

/* the literal/length table's code lengths, coded by the NT table:
 * 0 one zero, 1 3-18 zeros, 2 20-531 zeros, n a length of n - 2 */
static void read_c_length(void) {
    int i, count;
    unsigned int value, mask;

    count = (int)get_bits(CBIT);
    if (count == 0) {
        value = get_bits(CBIT);
        for (i = 0; i < NC; i++) c_length[i] = 0;
        for (i = 0; i < 4096; i++) c_table[i] = (unsigned short)value;
        return;
    }
    i = 0;
    while (i < count && i < NC) {
        value = pt_table[bit_buffer >> 8];
        if (value >= NT) {
            mask = 1U << 7;
            do {
                value = (bit_buffer & mask) ? right_child[value] : left_child[value];
                mask >>= 1;
            } while (value >= NT);
        }
        fill_buffer(pt_length[value]);
        if (value <= 2) {
            int zeros;
            if (value == 0) zeros = 1;
            else if (value == 1) zeros = (int)get_bits(4) + 3;
            else zeros = (int)get_bits(CBIT) + 20;
            while (--zeros >= 0 && i < NC) c_length[i++] = 0;
        } else {
            c_length[i++] = (unsigned char)(value - 2);
        }
    }
    while (i < NC) c_length[i++] = 0;
    make_table(NC, c_length, 12, c_table);
}

static unsigned int decode_c(void) {            /* a literal (0-255) or a length code */
    unsigned int symbol, mask;
    if (block_left == 0) {
        block_left = get_bits(16);
        read_pt_length(NT, TBIT, 3);
        read_c_length();
        read_pt_length(NP, PBIT, -1);
    }
    block_left--;
    symbol = c_table[bit_buffer >> 4];
    if (symbol >= NC) {
        mask = 1U << 3;
        do {
            symbol = (bit_buffer & mask) ? right_child[symbol] : left_child[symbol];
            mask >>= 1;
        } while (symbol >= NC);
    }
    fill_buffer(c_length[symbol]);
    return symbol;
}

static unsigned int decode_p(void) {            /* a match's distance less one */
    unsigned int symbol, mask;
    symbol = pt_table[bit_buffer >> 8];
    if (symbol >= NP) {
        mask = 1U << 7;
        do {
            symbol = (bit_buffer & mask) ? right_child[symbol] : left_child[symbol];
            mask >>= 1;
        } while (symbol >= NP);
    }
    fill_buffer(pt_length[symbol]);
    if (symbol != 0) symbol = (1U << (symbol - 1)) + get_bits((int)symbol - 1);
    return symbol;
}

/* the whole member into `output` (its original size known) */
static int decode_lh5(const unsigned char *packed, unsigned long packed_size, unsigned char *output,
                      unsigned long size) {
    unsigned long position = 0;
    input = packed;
    input_left = packed_size;
    bit_buffer = 0; sub_buffer = 0; sub_bits = 0;
    block_left = 0;
    table_error = 0;
    fill_buffer(16);
    while (position < size) {
        unsigned int code = decode_c();
        if (table_error) return 0;
        if (code < 256) {
            output[position++] = (unsigned char)code;
        } else {
            unsigned int length = code - (256 - THRESHOLD);
            unsigned long distance = (unsigned long)decode_p() + 1;
            if (distance > position || distance > DICTIONARY_SIZE) return 0;
            while (length-- > 0 && position < size) {
                output[position] = output[position - distance];
                position++;
            }
        }
    }
    return 1;
}

static unsigned int crc16(const unsigned char *data, unsigned long size) {   /* CRC-16/ARC, as LHA's */
    unsigned int crc = 0;
    unsigned long i;
    int bit;
    for (i = 0; i < size; i++) {
        crc ^= data[i];
        for (bit = 0; bit < 8; bit++) crc = (crc & 1) ? (crc >> 1) ^ 0xA001U : crc >> 1;
    }
    return crc;
}

static unsigned long little32(const unsigned char *bytes) {
    return (unsigned long)bytes[0] | ((unsigned long)bytes[1] << 8) | ((unsigned long)bytes[2] << 16)
         | ((unsigned long)bytes[3] << 24);
}

int main(int argc, char **argv) {
    FILE *file;
    unsigned char *archive;
    long archive_size;
    unsigned long at;
    int extracted = 0, failed = 0;

    if (argc < 3) { fprintf(stderr, "usage: unlha ARCHIVE OUTPUT_DIRECTORY [MEMBER]\n"); return 2; }
    file = fopen(argv[1], "rb");
    if (!file) { fprintf(stderr, "unlha: cannot open %s\n", argv[1]); return 2; }
    fseek(file, 0, SEEK_END);
    archive_size = ftell(file);
    fseek(file, 0, SEEK_SET);
    archive = malloc((size_t)archive_size + 1);
    if (!archive || fread(archive, 1, (size_t)archive_size, file) != (size_t)archive_size) {
        fprintf(stderr, "unlha: cannot read %s\n", argv[1]);
        return 2;
    }
    fclose(file);

    /* a header: its size, a checksum, "-lhN-", the packed and original
     * sizes, a time, an attribute, the level, the name, the CRC-16 */
    at = 0;
    while (at + 24 < (unsigned long)archive_size) {
        const unsigned char *header = archive + at;
        unsigned long header_size, packed_size, size, data_at;
        unsigned int name_length, stored_crc, level;
        char name[256], path[1024];
        unsigned char *output;
        unsigned int k;

        if (!(header[2] == '-' && header[3] == 'l' && header[4] == 'h' && header[6] == '-')) { at++; continue; }
        header_size = header[0];
        level       = header[20];
        name_length = header[21];
        if (header_size < 22 + name_length || level > 1 || at + header_size + 2 > (unsigned long)archive_size) {
            at++;
            continue;
        }
        packed_size = little32(header + 7);
        size        = little32(header + 11);
        stored_crc  = (unsigned int)header[22 + name_length] | ((unsigned int)header[23 + name_length] << 8);
        data_at     = at + header_size + 2;
        if (level == 1) {               /* extended headers follow; the packed size counts them */
            unsigned long next = (unsigned long)header[header_size] | ((unsigned long)header[header_size + 1] << 8);
            while (next != 0 && data_at + next <= (unsigned long)archive_size) {
                packed_size -= next;
                data_at += next;
                next = (unsigned long)archive[data_at - 2] | ((unsigned long)archive[data_at - 1] << 8);
            }
        }
        if (data_at + packed_size > (unsigned long)archive_size) { at++; continue; }
        for (k = 0; k < name_length && k < sizeof name - 1; k++) {
            char c = (char)header[22 + k];
            name[k] = c == '\\' ? '/' : (char)tolower((unsigned char)c);
        }
        name[k] = 0;
        at = data_at + packed_size;
        if (argc > 3) {
            char wanted[256];
            for (k = 0; argv[3][k] && k < sizeof wanted - 1; k++)
                wanted[k] = argv[3][k] == '\\' ? '/' : (char)tolower((unsigned char)argv[3][k]);
            wanted[k] = 0;
            if (strcmp(wanted, name) != 0) continue;
        }
        output = malloc(size ? size : 1);
        if (!output) { fprintf(stderr, "unlha: out of memory\n"); return 2; }
        if (memcmp(header + 2, "-lh0-", 5) == 0 && packed_size == size) {
            memcpy(output, archive + data_at, size);
        } else if (memcmp(header + 2, "-lh5-", 5) == 0) {
            if (!decode_lh5(archive + data_at, packed_size, output, size)) {
                fprintf(stderr, "unlha: %s: bad compressed data\n", name);
                failed = 1; free(output); continue;
            }
        } else {
            fprintf(stderr, "unlha: %s: method %.5s not supported\n", name, (const char *)header + 2);
            failed = 1; free(output); continue;
        }
        if (crc16(output, size) != stored_crc) {
            fprintf(stderr, "unlha: %s: CRC mismatch\n", name);
            failed = 1; free(output); continue;
        }
        sprintf(path, "%.700s/%.255s", argv[2], name);
        file = fopen(path, "wb");
        if (!file || fwrite(output, 1, size, file) != size) {
            fprintf(stderr, "unlha: cannot write %s\n", path);
            failed = 1;
        } else {
            printf("%s %lu bytes\n", name, size);
            extracted++;
        }
        if (file) fclose(file);
        free(output);
    }
    if (extracted == 0 && !failed) fprintf(stderr, "unlha: no member extracted\n");
    return (failed || extracted == 0) ? 1 : 0;
}
