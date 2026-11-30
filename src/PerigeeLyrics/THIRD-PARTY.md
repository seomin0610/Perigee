# Third-party notices

## kawarp

The backdrop shader in `src/RLBackdrop.m` (`kRLKawarpMSL`) is ported to Metal from [kawarp](https://github.com/better-lyrics/kawarp) by Better Lyrics, licensed under the MIT License:

```
MIT License

Copyright (c) 2026 Better Lyrics

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## Mochy Music

The BetterLyrics, YouLyPlus and Paxsenix sources in `src/RLSources.m` follow the providers in [Mochy Music](https://github.com/realidkroo/Mochy-Music) (GPL-3.0).

## AETHER

The on-device romanization in `src/RLRoman.m` and `src/RLHangul.c` is ported from [AETHER](https://github.com/GHOSTxASR/AETHER) (`Romaniser.kt`, `Hangul.kt`), licensed under GPL-3.0.

The Constellations lyrics style in `src/RLStars.m` is ported from AETHER (`Constellations.kt`, `WordTiming.kt`), and the One Line style in `src/RLInk.mm` from AETHER's Continuous line (`ui/lyrics/line`, itself from PODIUM), both GPL-3.0.

## d3-celestial

The real constellation figures in `src/RLSky.h` (star positions, lines and names) are generated from [d3-celestial](https://github.com/ofrohn/d3-celestial) data, licensed under the BSD 3-Clause License:

```
Copyright (c) 2015, Olaf Frohn
All rights reserved.

Redistribution and use in source and binary forms, with or without modification, are permitted provided that the following conditions are met:

1. Redistributions of source code must retain the above copyright notice, this list of conditions and the following disclaimer.

2. Redistributions in binary form must reproduce the above copyright notice, this list of conditions and the following disclaimer in the documentation and/or other materials provided with the distribution.

3. Neither the name of the copyright holder nor the names of its contributors may be used to endorse or promote products derived from this software without specific prior written permission.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT HOLDER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
```

## WeSpeaker ResNet34 speaker model

`RLSpeaker.mlmodel` (baked into the dylib, used by `src/RLDuet.m` to tell duet singers apart) is the speaker embedding model of [pyannote/speaker-diarization-community-1](https://huggingface.co/pyannote/speaker-diarization-community-1) by pyannoteAI, licensed under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/). The network is WeSpeaker's ResNet34 ([wenet-e2e/wespeaker](https://github.com/wenet-e2e/wespeaker), Apache License 2.0), trained on VoxCeleb. Changes: converted to Core ML with 16-bit weights by `speaker.py`, fixed 2 s input. `RLFbank` in `src/RLDuet.c` reimplements the Kaldi filterbank features the model expects.
