# Third-party notices

Boaz includes the following third-party components. The same notices appear in each app under Settings › About.

## GRDB.swift

- Use: SQLite database access in BoazKit
- Source: https://github.com/groue/GRDB.swift
- License: MIT

```
Copyright (C) 2015-2025 Gwendal Roué

Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated
documentation files (the "Software"), to deal in the Software without restriction, including without limitation the
rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit
persons to whom the Software is furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all copies or substantial portions of the
Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE
WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR
COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR
OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
```

## EasyList

- Use: ad and tracker blocking rules (EasyList and EasyPrivacy). The Chromium build blocks with them directly; the
  WebKit builds get the same pinned lists converted to WebKit content-blocker format in
  [`Apps/Browser/content_blocker.json`](Apps/Browser/content_blocker.json) by
  [`Tools/chromium/build-webkit-rules.py`](Tools/chromium/build-webkit-rules.py)
- Source: https://easylist.to (pinned versions in
  [`Tools/chromium/adblock/lists.lock.json`](Tools/chromium/adblock/lists.lock.json))
- License: [Creative Commons Attribution-ShareAlike 3.0](https://creativecommons.org/licenses/by-sa/3.0/), by
  the EasyList authors. The converted rule list is an adaptation and is distributed under the same license.

## Sparkle

- Use: updates for the Mac app downloaded from GitHub Releases (the DMG build only; the App Store build doesn't
  contain it)
- Source: https://github.com/sparkle-project/Sparkle
- License: MIT. Sparkle also contains bsdiff 4.3 (Colin Percival), sais-lite (Yuta Mori), Ed25519 (Orson Peters)
  and SUSignatureVerifier (Mark Hamlin) under their own permissive licenses, whose full texts are in
  [Sparkle's LICENSE](https://github.com/sparkle-project/Sparkle/blob/2.10.1/LICENSE).

```
Copyright (c) 2006-2013 Andy Matuschak.
Copyright (c) 2009-2013 Elgato Systems GmbH.
Copyright (c) 2011-2014 Kornel Lesiński.
Copyright (c) 2015-2017 Mayur Pawashe.
Copyright (c) 2014 C.W. Betts.
Copyright (c) 2014 Petroules Corporation.
Copyright (c) 2014 Big Nerd Ranch.
All rights reserved.

Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated
documentation files (the "Software"), to deal in the Software without restriction, including without limitation the
rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit
persons to whom the Software is furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all copies or substantial portions of the
Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE
WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR
COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR
OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
```
