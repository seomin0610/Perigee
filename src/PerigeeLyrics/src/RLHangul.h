// syl: n Hangul syllables (U+AC00..U+D7A3); out needs n * 8 + 1 bytes; ends[i] = where syllable i's letters end in out
void RLHangul(const unsigned short *syl, int n, char *out, int *ends);
