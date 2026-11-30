#include <stddef.h>

#define RL_FB_BINS 80
#define RL_FB_WIN 400
#define RL_FB_HOP 160
#define RL_FB_FFT 512
#define RL_SPK_RATE 16000
#define RL_SPK_FRAMES 198
#define RL_SPK_DIM 256

size_t RLFbankFrames(size_t samples);
void RLFbank(const float *x, size_t samples, float *out);
int RLDuetSplit(const float *emb, const float *time, size_t windows, const double *start, const double *end, size_t lines, unsigned char *side, float *cos);
