<!-- area: Compatibility -->
- **Fix a variable that `variable` declared and `unset` removed** (#2599): its name stayed in `info vars` and in memory when `unset` used the full name or a link. Each `http::geturl` left one such name behind, also after `http::cleanup`.
