# frontend

Static landing page for StorageHub. Plain HTML, CSS and JS: no build step, no dependencies, no external requests.

- `index.html`: the page (hero with an interactive popover, main window tour, safety, targets, cost, install).
- `styles.css`: tokens copied from `App/StorageHub/Design/Theme.swift` (paper, sheet, ink, graphite, rule, faint, signal), light and dark.
- `script.js`: appearance switch (auto / light / dark), tab sets, copy button.
- `assets/`: the app icon, copied from the asset catalog.

The numbers in the mockups are sample data. The measured ones (0.67% idle CPU, 24 MB) come from `docs/PERFORMANCE.md`; update them if that audit changes.

Preview locally:
```sh
python3 -m http.server -d frontend 8080   # then open http://localhost:8080
```

It can be deployed as-is to GitHub Pages, Netlify or any static host.
