# The fonts of the site

The docs site uses IBM Plex Sans for the text, IBM Plex Serif for the headings, and IBM Plex Mono for the code. The files in `docs/site/fonts/` are the Latin-1 subsets in WOFF2 from the official releases of IBM, with no change. `site.css` loads them with `@font-face`, after a font of the same name on the computer.

The license is the SIL Open Font License 1.1, with the Reserved Font Name "Plex". `docs/site/fonts/LICENSE-IBM-Plex.txt` is the license file of the release. The OFL permits the use, the bundling, and the serving of the fonts with the license text. It does not permit the sale of the fonts alone.

| File | Release | SHA-256 |
|---|---|---|
| `IBMPlexMono-Bold-Latin1.woff2` | [@ibm/plex-mono@2.5.0](https://github.com/IBM/plex/releases/tag/%40ibm%2Fplex-mono%402.5.0) | `e256c6e8225a8792d0274ac83ead8d668b3c0668f9bd8d36a57a56594ef777e5` |
| `IBMPlexMono-Regular-Latin1.woff2` | [@ibm/plex-mono@2.5.0](https://github.com/IBM/plex/releases/tag/%40ibm%2Fplex-mono%402.5.0) | `e8993d946649b9d01abb1ed06d574b19d8ea3e66b5c3948602db335c44c18e56` |
| `IBMPlexSans-Italic-Latin1.woff2` | [@ibm/plex-sans@1.3.6](https://github.com/IBM/plex/releases/tag/%40ibm%2Fplex-sans%401.3.6) | `8b14bb07ba4f906c70417543b96449abc849c67c9520a9e0c72c4fd6816aec6a` |
| `IBMPlexSans-Regular-Latin1.woff2` | [@ibm/plex-sans@1.3.6](https://github.com/IBM/plex/releases/tag/%40ibm%2Fplex-sans%401.3.6) | `bdb53f2af84b15e0a742428f5e199dacc3e6fd60776f0aebd9f700e2c97c960f` |
| `IBMPlexSans-SemiBold-Latin1.woff2` | [@ibm/plex-sans@1.3.6](https://github.com/IBM/plex/releases/tag/%40ibm%2Fplex-sans%401.3.6) | `8251b7fc61b580c2f52550fa69b3c49fb94fc333815ad301ca6b1f6d15420f85` |
| `IBMPlexSerif-Medium-Latin1.woff2` | [@ibm/plex-serif@2.0.0](https://github.com/IBM/plex/releases/tag/%40ibm%2Fplex-serif%402.0.0) | `3c9cce76ac4f3ced490650e2688f926e19f3da6cb49245db0a3b1c35d45c3253` |
| `IBMPlexSerif-SemiBold-Latin1.woff2` | [@ibm/plex-serif@2.0.0](https://github.com/IBM/plex/releases/tag/%40ibm%2Fplex-serif%402.0.0) | `c1487f9484cc8f04c656f7f074724154a04fdefd2ce7ffeab653f517bb4d366d` |

Each file is in `fonts/split/woff2/` of the zip of its release (https://github.com/IBM/plex/releases), downloaded on 2026-11-30.
