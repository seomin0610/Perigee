#include <stdint.h>

typedef struct TTFlac TTFlac;

TTFlac *TTFlacNew(void);
void TTFlacFree(TTFlac *m);
long long TTFlacFeed(TTFlac *m, const uint8_t *src, long long len, long long avail);
long long TTFlacAvail(const TTFlac *m);
void TTFlacRead(const TTFlac *m, const uint8_t *src, long long from, uint8_t *dst, long long count);
int TTFlacSave(const TTFlac *m, const uint8_t *src, const char *path);
