// tb/core/external_events.h: INTR and NMI for tb/core (step4_plan.md M6d), HSoC's schedule (its
// tb/cpu/irq_schedule.h): with HPRO_IRQ=SEED, events at random times; a program can also ask for one itself (a
// directed test): a dword OUT to IRQ_PORT raises one `delay` clocks after the write, bits 15:0 the delay, bit 16
// NMI (else INTR, its vector bits 31:24), bit 17 both together; its first request turns the machinery on with no
// random schedule. Otherwise one event at a time: INTR is raised with a vector from 20h-2Fh
// and held until the second INTA cycle (or dropped after DROP_AFTER clocks unanswered, as a controller may: a REP
// string's batch on the slowest bus fits, the core taking an event between batches); NMI is a two-clock pulse.
// The next comes 200-4000 clocks after the core took the last. Nothing is raised before the program first sets IF
// (its gates are in place then), nor after its end (`stop`).
#include <cstdint>

struct ExternalEvents {
    static constexpr uint16_t IRQ_PORT = 0xFFE4;
    static constexpr unsigned long DROP_AFTER = 100000;   // (HSoC's 20000 is less than a batch of 4096 dwords
                                                         // stored at its slowest bus's 6.5 clocks each)
    enum { INTR = 1, NMI };
    bool enabled = false;
    bool armed = false;                 // the program has set IF once
    bool directed = false;              // the program asks (IRQ_PORT): no random events
    uint32_t state = 0;                 // its own random numbers (the bus slave's are unchanged)
    unsigned long next_at = 0;          // the next random event's clock
    bool asked = false;                 // a directed request waits for its clock
    unsigned long asked_at = 0;
    uint32_t asked_value = 0;
    bool intr_raised = false, nmi_raised = false;   // raised and not yet taken by the core
    bool intr = false;                  // the pins, as driven
    int nmi_left = 0;                   // NMI's pulse: clocks left
    unsigned long intr_since = 0;
    bool acknowledged = false;          // the core has run the INTA pair: it takes INTR
    uint8_t vector = 0;                 // INTR's, for the INTA pair
    unsigned long raised = 0, taken = 0, waited = 0;   // (waited: instructions the model could have taken it at)

    uint32_t random() { state ^= state << 13; state ^= state >> 17; state ^= state << 5; return state; }
    void seed(unsigned long s) { enabled = true; state = (uint32_t)s * 2654435761u + 12345; next_at = 500 + random() % 2000; }
    void arm(unsigned long now) { if (enabled && !armed) { armed = true; next_at = now + 100 + random() % 2000; } }
    void ask(unsigned long now, uint32_t value) {        // an OUT to IRQ_PORT
        if (!directed) { enabled = armed = directed = true; }
        asked = true; asked_at = now + (value & 0xFFFF); asked_value = value;
    }
    void stop() { enabled = false; if (intr_raised && !acknowledged) intr = intr_raised = false; }
    bool raised_any() const { return intr_raised || nmi_raised; }
    void raise_nmi() { raised++; waited = 0; nmi_raised = true; nmi_left = 2; }
    void raise_intr(unsigned long now, uint8_t intr_vector) {
        raised++; waited = 0;
        intr_raised = intr = true; intr_since = now; acknowledged = false; vector = intr_vector;
    }
    // each clock, before the edge: the pins
    void clock(unsigned long now, bool &intr_pin, bool &nmi_pin) {
        if (nmi_left > 0) nmi_left--;
        if (enabled && armed) {
            if (intr_raised && !acknowledged && now - intr_since > DROP_AFTER) {
                intr = intr_raised = false;
                next_at = now + 200;
            }
            if (!raised_any() && directed && asked && now >= asked_at) {
                asked = false;
                bool both = asked_value >> 17 & 1, as_nmi = asked_value >> 16 & 1;
                if (as_nmi || both) raise_nmi();
                if (!as_nmi || both) raise_intr(now, (uint8_t)(asked_value >> 24));
            } else if (!raised_any() && !directed && now >= next_at) {
                if (random() % 4 == 0) raise_nmi();
                else raise_intr(now, (uint8_t)(0x20 + random() % 16));
            }
        }
        intr_pin = intr;
        nmi_pin = nmi_left > 0;
    }
    void inta_done() { acknowledged = true; intr = false; }   // the second INTA cycle's ready
    void took(unsigned long now, int kind) {
        if (kind == INTR) intr_raised = acknowledged = false; else nmi_raised = false;
        taken++; next_at = now + 200 + random() % 3800;
    }
};
