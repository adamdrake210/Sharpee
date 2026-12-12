# Sharpee brand files

Red: `#E11D2E` · Ink: `#1A0B0C`

## macOS app icon (Dock)

**Xcode project:** in the Project navigator, open `Assets.xcassets` and delete the existing `AppIcon`. Then drag `macOS/AppIcon.appiconset` into the asset catalog, and check that the target's *App Icon* setting is `AppIcon`. Clean and build (⇧⌘K, ⌘B).

**Swift Package / no asset catalog:** copy `macOS/Sharpee.icns` into your `.app` bundle at `Contents/Resources/`. Then add `CFBundleIconFile` = `Sharpee` to `Info.plist`.

If the Dock keeps showing the old icon: `killall Dock`.

The icon follows Apple's macOS grid: an 824 px rounded body on a 1024 px canvas, with a soft shadow baked in.

## GitHub README

Commit the `svg/` folder (e.g. as `.github/assets/`). Then use this, which switches automatically between GitHub's light and dark themes:

```html
<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset=".github/assets/sharpee-lockup-dark.svg">
    <img src=".github/assets/sharpee-lockup-light.svg" alt="Sharpee" width="420">
  </picture>
</p>
```

All text in the lockups is converted to outlines, so no fonts are needed.

## Files

- `svg/sharpee-lockup-light.svg` / `-dark.svg`: icon + wordmark + tagline
- `svg/sharpee-mark.svg`: rounded-square icon with no margin (favicon, social avatar)
- `svg/sharpee-app-icon-macos.svg`: master for the app icon
- `png/`: PNG versions of the above (lockups at 2×)

Fonts: Archivo Black (wordmark), Inter Medium (tagline), both under the SIL Open Font License.
