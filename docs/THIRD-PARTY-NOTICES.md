# Third-party notices

Findx application code and icon artwork are original for this project. QSpace is referenced for behavioral research only; no QSpace source code, binaries, icons, or commercial assets are incorporated.

## rclone

Bundled binary: rclone 1.76.1, installed from Homebrew's official core formula.
License: MIT. Copyright (C) 2012–2026 by Nick Craig-Wood and contributors.
Source and license: https://github.com/rclone/rclone and https://github.com/rclone/rclone/blob/master/COPYING

Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated documentation files (the “Software”), to deal in the Software without restriction, including without limitation the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit persons to whom the Software is furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED “AS IS”, WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.

## 7-Zip

Bundled binary: 7zz 26.06, installed from Homebrew's official sevenzip formula.
Copyright (C) 1999–2026 Igor Pavlov. 7-Zip uses the GNU LGPL with additional licensing for some portions, including the unRAR restriction. Full notices are included as `7zip-License.txt` in the installed app Resources. Source: https://www.7-zip.org/ and https://www.7-zip.org/license.txt

## libarchive

Findx dynamically links the libarchive supplied by macOS. Only public API headers from libarchive v3.8.4 are included in `Sources/CArchive/include/`; their original BSD copyright and license notices are retained in each header. Source: https://github.com/libarchive/libarchive

## Swift Markdown and cmark

Markdown parsing uses Swift Markdown 0.9.0 and its swift-cmark 0.9.0 dependency, pinned in Package.resolved. Swift Markdown is licensed under Apache 2.0; swift-cmark contains BSD and MIT notices. The original full notices are bundled as `SwiftMarkdown-License.txt`, `SwiftMarkdown-Notice.txt` and `cmark-License.txt`. Sources: https://github.com/swiftlang/swift-markdown and https://github.com/swiftlang/swift-cmark. Parsing runs locally; Findx renders native views and does not execute Markdown HTML or automatically fetch remote images.

Apple frameworks, SF Symbols, the system Liquid Glass renderer, Icon Composer, and asset compiler are used under the installed Apple SDK terms. They are not bundled as third-party frameworks.

## Tinos Regular

The Findx icon uses vector outlines of F and x from [Tinos Regular](https://github.com/googlefonts/tinos), copyright 2026 The Tinos Project Authors, licensed under the [SIL Open Font License 1.1](https://github.com/googlefonts/tinos/blob/main/OFL.txt). No font file is bundled.
