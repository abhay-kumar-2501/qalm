# Third-party notices

qalm includes the following third-party software. It is listed here to meet its license terms.
The names below credit the authors. They do not mean the authors endorse qalm.

## mediaremote-adapter

- What it does in qalm: lets the Island read the system's Now Playing information (title,
  artist, cover and the player's supported commands) for any app, and send play, pause, next and
  previous. qalm builds it from source (`scripts/build-mediaremote-adapter.sh`) and ships it
  as `Contents/Frameworks/MediaRemoteAdapter.framework` and
  `Contents/Resources/mediaremote-adapter.pl`.
- Source: https://github.com/ungive/mediaremote-adapter
- Version: tag `v0.9.1`, commit `ca788dc4375c50433e64c7891a8002eda2018a3d` (the latest tagged
  release when it was vendored, 2026-12-10). The vendored files in `vendor/mediaremote-adapter/`
  are byte-identical to that commit. Only the build files and the sources the framework needs are
  included (no README, test client or helper scripts).
- Copyright:
  - Copyright (c) 2025, Jonas van den Berg and contributors
  - Copyright (c) 2026 Jonas van den Berg (`src/adapter/commands.h`, `src/adapter/commands.m`)
  - Copyright (c) 2025 Alexander5015 (`src/adapter/test.m`, `src/test/NowPlayingTest.h`)
- License: BSD 3-Clause, reproduced in full below.

```
BSD 3-Clause License

Copyright (c) 2025, Jonas van den Berg and contributors

Redistribution and use in source and binary forms, with or without
modification, are permitted provided that the following conditions are met:

1. Redistributions of source code must retain the above copyright notice, this
   list of conditions and the following disclaimer.

2. Redistributions in binary form must reproduce the above copyright notice,
   this list of conditions and the following disclaimer in the documentation
   and/or other materials provided with the distribution.

3. Neither the name of the copyright holder nor the names of its
   contributors may be used to endorse or promote products derived from
   this software without specific prior written permission.

THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS"
AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE
IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE
DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT HOLDER OR CONTRIBUTORS BE LIABLE
FOR ANY DIRECT, INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL
DAMAGES (INCLUDING, BUT NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR
SERVICES; LOSS OF USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER
CAUSED AND ON ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY,
OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
```
