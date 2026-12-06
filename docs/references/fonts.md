# The fonts of the site

The docs site uses Inter for the text and the headings, and IBM Plex Mono for the code. `site.css` loads the files of `docs/site/fonts/` with `@font-face`, after a font of the same name on the computer. The header of each page uses `bb.css` of the beetlebug site kit, and `docs/site/kit/fonts/` has the same font files and licenses for it. No page loads a font from another site.

Both fonts have the SIL Open Font License 1.1. The license permits the use, the bundling, and the serving of the fonts with the license text. It does not permit the sale of the fonts alone.

## Inter

`Inter-Regular.ttf` and `Inter-Bold.ttf` are copies of `assets/fonts/` of ztk (https://github.com/beetlebugorg/ztk), from `extras/ttf/` of the release archive 4.1 of Inter (https://github.com/rsms/inter/releases), with no change. The license is `docs/site/fonts/LICENSE-Inter.txt`, the license file of that archive.

| File | SHA-256 |
|---|---|
| `Inter-Regular.ttf` | `40d692fce188e4471e2b3cba937be967878f631ad3ebbbdcd587687c7ebe0c82` |
| `Inter-Bold.ttf` | `288316099b1e0a47a4716d159098005eef7c0066921f34e3200393dbdb01947f` |

## IBM Plex Mono

The files are the Latin-1 subsets in WOFF2 from `fonts/split/woff2/` of the release [@ibm/plex-mono@2.5.0](https://github.com/IBM/plex/releases/tag/%40ibm%2Fplex-mono%402.5.0), downloaded on 2026-11-30, with no change. The Reserved Font Name is "Plex". The license is `docs/site/fonts/LICENSE-IBM-Plex.txt`, the license file of the release.

| File | SHA-256 |
|---|---|
| `IBMPlexMono-Regular-Latin1.woff2` | `e8993d946649b9d01abb1ed06d574b19d8ea3e66b5c3948602db335c44c18e56` |
| `IBMPlexMono-Bold-Latin1.woff2` | `e256c6e8225a8792d0274ac83ead8d668b3c0668f9bd8d36a57a56594ef777e5` |
