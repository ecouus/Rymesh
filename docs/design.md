# Visual design (phase 7)

The Flutter client follows the visual language of Clawket (https://github.com/p697/clawket):
quiet monochrome surfaces, one soft tint for the user's own messages, round agent avatars,
pill-shaped controls, hairline edges instead of shadows in dark mode.

Licence note: Clawket is published under AGPL-3.0. Only design values (colours, sizes, radii,
layout ideas) were read from its theme files; no code, name, logo, image, icon or text was copied.
Icons are Material icons (Apache-2.0) from the Flutter SDK.

## Tokens (all in `flutter_app/lib/ui/theme.dart`)

| Token | Light | Dark | Flutter slot |
|---|---|---|---|
| canvas | #FFFFFF | #19191A | `scaffoldBackgroundColor`, `colorScheme.surface` |
| canvas grouped | #F4F4F3 | #111112 | `surfaceContainerLowest` (settings, files background) |
| surface (bubbles, fields, tool rows) | #F2F2F1 | #29292B | `surfaceContainer` |
| surface floating (cards, sheets, menus) | #FFFFFF | #252526 | `surfaceContainerLow` |
| ink | #171718 | #F7F7F6 | `primary`, `onSurface` |
| ink secondary | #616164 | #B1B1B4 | `onSurfaceVariant` |
| line | #DEDEDD | #39393B | `outline` (0.5 px) |
| user bubble tint | #E3EBFF | #1F2C4A | `RymeshTheme.userBubble` |
| good / warn / bad | #178A6A / #D9791C / #D64545 | - / - / #E06060 | `success`, `warning`, `error` |

Agent avatars are solid circles (Codex green, Claude orange, Hermes magenta) with a white glyph.

Type scale (system font): display 28/38, title 20/26, body 17/24, secondary 15/20, caption 13/18,
meta 12/16; weights 400 and 600 only.

Spacing: 4 px grid (4, 8, 12, 16, 24, 32). Radii: bubble 18, card 16, grouped row 14,
composer 26, sheet 28, tool row 12, buttons and chips fully round.
Elevation: none for flat cards (0.5 px line), a soft shadow only for the floating add button and
menus in light mode; dark mode drops shadows.
Motion: 200 ms ease-out.

## Layout patterns

- Header: transparent bar, 40 px round buttons (`HeaderButton`, `HeaderBack` in
  `lib/ui/widgets/chrome.dart`); in chat the title is a pill with the agent avatar, the session
  title and a one-line status.
- Home: device switcher as the large title, hero kept as is, roster rows (52 px avatar, bold title,
  one-line secondary subtitle, time at the right) and a black round add button at the bottom right.
- Chat: user bubble tinted and right aligned, assistant text in a grey bubble (max 90 percent width),
  tool calls and reasoning as collapsible rows (12 px radius, name plus one-line summary),
  approval cards on a floating card with an amber shield badge and pill buttons.
- Composer: one rounded box holding the text field, then a row with the profile / model / slash
  pills and the round send (or stop) button.
- Settings and files: grouped background with white (floating) rounded rows.
- Terminal: the terminal sits in a rounded card between the header and the key row.
