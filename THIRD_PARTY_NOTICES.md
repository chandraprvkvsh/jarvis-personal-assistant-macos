# Third-party notices

This project is MIT licensed. It bundles no third-party library, no model, no voice and no recording. It does include
third-party data and text, listed below. Its Swift code uses only Apple's frameworks and
SQLite, which are part of macOS.

## Data tables in this repository

These files are derived from Unicode data and stay under the Unicode License V3 (text below):

- in `Packages/vitalis-mac/Sources/VitalisSafety/Resources/`: `confusables_ascii.v1.txt`, `default_ignorable.v1.txt`, `casefold.v1.txt`,
  `unicode_categories.v1.txt`, `unicode_normalization.v1.txt`
- the Unicode case tables in `Packages/KitRituals/Sources/KitRituals/Generated/RitualsData.swift`

`Packages/KitAdvice/Sources/KitAdvice/Resources/html_entities.json` lists the character names of the HTML standard.
`Packages/KitSources/Sources/KitSources/Generated/ZoneNames.swift` lists the names of the IANA time zone database, which is in the public domain.

## NHS website content

Contains public sector information licensed under the Open Government Licence v3.0.

- Licence: https://www.nationalarchives.gov.uk/doc/open-government-licence/version/3/
- NHS website terms: https://www.nhs.uk/our-policies/terms-and-conditions/ (checked 2026-12-28)
- Where: some sign lists and helpline text in `red_flags.v1.json` and `resources.v1.json` in
  `Packages/vitalis-mac/Sources/VitalisSafety/Resources/`. Page links and check dates are in
  [Vitalis `SOURCES.md`](https://github.com/chandraprvkvsh/vitalis/blob/main/src/vitalis/safety/data/SOURCES.md).

The text is shortened, partly reworded and not refreshed from the NHS website, so it does not carry NHS clinical
approval. The NHS does not endorse this project. The MIT licence does not cover this material.

## Not in this repository

You may install these yourself. They keep their own licences.

| Part | Licence |
|---|---|
| Kokoro-82M voice model | Apache-2.0 |
| kokoro-onnx, onnxruntime | MIT |
| phonemizer, espeak-ng (used by kokoro-onnx) | **GPL-3.0-or-later** |
| Momentum, and the Python packages it installs | MIT; see its own notices |

If you pass Jarvis on together with the GPL parts, the GPL applies to what you pass on. This repository and the app it builds do not contain them.
Your language model has its own licence too. Some allow no commercial use.

## Unicode License V3

```text
COPYRIGHT AND PERMISSION NOTICE

Copyright © 1991-2026 Unicode, Inc.

NOTICE TO USER: Carefully read the following legal agreement. BY
DOWNLOADING, INSTALLING, COPYING OR OTHERWISE USING DATA FILES, AND/OR
SOFTWARE, YOU UNEQUIVOCALLY ACCEPT, AND AGREE TO BE BOUND BY, ALL OF THE
TERMS AND CONDITIONS OF THIS AGREEMENT. IF YOU DO NOT AGREE, DO NOT
DOWNLOAD, INSTALL, COPY, DISTRIBUTE OR USE THE DATA FILES OR SOFTWARE.

Permission is hereby granted, free of charge, to any person obtaining a
copy of data files and any associated documentation (the "Data Files") or
software and any associated documentation (the "Software") to deal in the
Data Files or Software without restriction, including without limitation
the rights to use, copy, modify, merge, publish, distribute, and/or sell
copies of the Data Files or Software, and to permit persons to whom the
Data Files or Software are furnished to do so, provided that either (a)
this copyright and permission notice appear with all copies of the Data
Files or Software, or (b) this copyright and permission notice appear in
associated Documentation.

THE DATA FILES AND SOFTWARE ARE PROVIDED "AS IS", WITHOUT WARRANTY OF ANY
KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF
MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT OF
THIRD PARTY RIGHTS.

IN NO EVENT SHALL THE COPYRIGHT HOLDER OR HOLDERS INCLUDED IN THIS NOTICE
BE LIABLE FOR ANY CLAIM, OR ANY SPECIAL INDIRECT OR CONSEQUENTIAL DAMAGES,
OR ANY DAMAGES WHATSOEVER RESULTING FROM LOSS OF USE, DATA OR PROFITS,
WHETHER IN AN ACTION OF CONTRACT, NEGLIGENCE OR OTHER TORTIOUS ACTION,
ARISING OUT OF OR IN CONNECTION WITH THE USE OR PERFORMANCE OF THE DATA
FILES OR SOFTWARE.

Except as contained in this notice, the name of a copyright holder shall
not be used in advertising or otherwise to promote the sale, use or other
dealings in these Data Files or Software without prior written
authorization of the copyright holder.
```
