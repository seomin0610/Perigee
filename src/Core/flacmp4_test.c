#include "FlacMP4.c"
#include <assert.h>

// flacmp4_test in.flac out.m4a: remuxes in random chunks, then ffmpeg must decode both to the same PCM, whole and after a seek
static void md5(const char *args, char *out) {
	char cmd[2048];
	snprintf(cmd, sizeof cmd, "ffmpeg -v error %s -f md5 - 2>&1", args);
	FILE *p = popen(cmd, "r");
	assert(p && fgets(out, 128, p));
	pclose(p);
}

int main(int argc, char **argv) {
	assert(argc == 3);
	FILE *f = fopen(argv[1], "rb");
	assert(f);
	fseek(f, 0, SEEK_END);
	long long len = ftell(f);
	rewind(f);
	uint8_t *src = malloc(len);
	assert(fread(src, 1, len, f) == (size_t)len);
	fclose(f);

	TTFlac *bad = TTFlacNew();
	assert(TTFlacFeed(bad, (const uint8_t *)"ID3\3abcdefgh", 12, 12) == -1);
	TTFlacFree(bad);

	TTFlac *m = TTFlacNew();
	long long avail = 0, out = 0, last = 0;
	srand(1);
	while (avail < len) {
		avail += 1 + rand() % 70000;
		if (avail > len) avail = len;
		out = TTFlacFeed(m, src, len, avail);
		assert(out >= 0);
		long long a = TTFlacAvail(m);
		assert(a >= last && a <= out);
		last = a;
	}
	assert(out > 0 && TTFlacAvail(m) == out);
	assert(TTFlacSave(m, src, argv[2]));
	printf("%u frames, %u fragments, %lld -> %lld bytes\n", m->n, frags(m), len, out);

	char a[128], b[128], args[1100];
	const char *seeks[] = { "", "-ss 61.37 -t 3", "-ss 100 -t 3" };
	for (int i = 0; i < 3; i++) {
		snprintf(args, sizeof args, "%s -i '%s'", seeks[i], argv[1]);
		md5(args, a);
		snprintf(args, sizeof args, "%s -i '%s'", seeks[i], argv[2]);
		md5(args, b);
		printf("%-16s %s", seeks[i][0] ? seeks[i] : "whole", b);
		assert(!strcmp(a, b) && !strncmp(a, "MD5=", 4));
	}
	puts("ok");
	return 0;
}
