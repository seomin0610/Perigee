#include <stddef.h>

#define HE_MAXF 20
#define HE_MAXCH 8

enum { HEPeak, HELowShelf, HEHighShelf };

typedef struct {
	int type;
	double fc, gain, q;
} HEFilter;

typedef struct {
	double preamp;
	int n;
	HEFilter f[HE_MAXF];
} HEProfile;

typedef struct {
	double rate, gain, c[HE_MAXF][5], z[HE_MAXF][HE_MAXCH][2];
	unsigned ch;
	int n;
} HEDSP;

int HEParse(const char *text, HEProfile *out);
void HEDSPSet(HEDSP *d, const HEProfile *p, double rate, unsigned ch);
void HEDSPRun(HEDSP *d, float **p, unsigned stride, size_t frames);
double HEResponse(const HEDSP *d, double hz);
