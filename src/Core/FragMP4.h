#include <stdint.h>

typedef struct {
	unsigned part;
	long long skip, len, out;
} TTFragChunk;

typedef struct TTFrag TTFrag;

TTFrag *TTFragNew(unsigned parts, const long long *sizes, const uint8_t *const *heads, const long long *headLens);
void TTFragFree(TTFrag *f);
long long TTFragLength(const TTFrag *f);
long long TTFragHeaderLength(const TTFrag *f);
unsigned TTFragCount(const TTFrag *f);
const TTFragChunk *TTFragChunks(const TTFrag *f);
void TTFragRead(const TTFrag *f, const uint8_t *src, const long long *starts, long long from, uint8_t *dst, long long count);
int TTFragSave(const TTFrag *f, const uint8_t *src, const long long *starts, const char *path);
