/* ctype.h: ASCII only (the Quake port) */
#ifndef QUAKE_CTYPE_H
#define QUAKE_CTYPE_H
int isdigit(int c);
int isspace(int c);
int isalpha(int c);
int isalnum(int c);
int isupper(int c);
int islower(int c);
int isprint(int c);
int isxdigit(int c);
int toupper(int c);
int tolower(int c);
#endif
