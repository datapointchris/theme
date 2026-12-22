# Neovim Generator Analysis

## Key Finding

A theme.yml can declare `syntax_*` fields in its extended palette. They hold the colors the theme's author intended for each syntax element. **A mapping from base16 slots alone gets most of them wrong for some themes.** It matched one element in seven for Kanagawa, and six in seven for Gruvbox.

This is why the Neovim generator reads the extended key first and uses a base16 slot only as the fallback. The yazi generator follows the same rule.

## Comparison: Base16 Mapping vs Author's Intent

Each table compares the base16 fallback for an element with the `syntax_*` value that the theme.yml held when this was measured. Four of the measured Rose-Pine values differ from the ones in `themes/rose-pine/theme.yml`: comment, number, function, and keyword. That file is the authority on the theme's colors.

### Kanagawa

| Element | Base16 mapping | Author's Intent (syntax_*) | Match? |
| --- | --- | --- | --- |
| comment | base03 → #727169 | syntax_comment: #727169 | ✓ |
| string | base0B → #76946a (autumnGreen) | syntax_string: #98bb6c (springGreen) | ✗ |
| number | base0E → #957fb8 (oniViolet) | syntax_number: #d27e99 (sakuraPink) | ✗ |
| function | base0B → #76946a (autumnGreen) | syntax_function: #7e9cd8 (crystalBlue) | ✗ |
| keyword | base08 → #c34043 (autumnRed) | syntax_keyword: #957fb8 (oniViolet) | ✗ |
| type | base0A → #c0a36e (boatYellow2) | syntax_type: #7aa89f (waveAqua2) | ✗ |
| operator | base09 → #ffa066 (surimiOrange) | syntax_operator: #c0a36e (boatYellow2) | ✗ |

**Match rate: 1/7 (14%)**

### Gruvbox

| Element | Base16 mapping | Author's Intent (syntax_*) | Match? |
| --- | --- | --- | --- |
| comment | base03 → #665c54 | syntax_comment: #928374 | ✗ |
| string | base0B → #b8bb26 | syntax_string: #b8bb26 | ✓ |
| number | base0E → #d3869b | syntax_number: #d3869b | ✓ |
| function | base0B → #b8bb26 | syntax_function: #b8bb26 | ✓ |
| keyword | base08 → #fb4934 | syntax_keyword: #fb4934 | ✓ |
| type | base0A → #fabd2f | syntax_type: #fabd2f | ✓ |
| operator | base09 → #fe8019 | syntax_operator: #fe8019 | ✓ |

**Match rate: 6/7 (86%)** - Only comment is wrong!

### Rose-Pine

| Element | Base16 mapping | Author's Intent (syntax_*) | Match? |
| --- | --- | --- | --- |
| comment | base03 → #6e6a86 | syntax_comment: #6e6a86 | ✓ |
| string | base0B → #31748f (pine) | syntax_string: #f6c177 (gold) | ✗ |
| number | base0E → #eb6f92 (love) | syntax_number: #ebbcba (rose) | ✗ |
| function | base0B → #31748f (pine) | syntax_function: #c4a7e7 (iris) | ✗ |
| keyword | base08 → #eb6f92 (love) | syntax_keyword: #eb6f92 (love) | ✓ |
| type | base0A → #ebbcba (rose) | syntax_type: #9ccfd8 (foam) | ✗ |
| operator | base09 → #f6c177 (gold) | syntax_operator: #908caa (subtle) | ✗ |

**Match rate: 2/7 (29%)**

## What a Base16-Only Theme Looks Like

1. **Kanagawa**: strings and functions share one dull green, where the original plugin uses springGreen and crystalBlue
2. **Rose-Pine**: strings are dark teal (pine), where the original uses warm gold
3. **Gruvbox**: mostly correct, but comments are too dark

## Why a Fixed Mapping Fails

A base16 slot carries one color, and a fixed mapping gives that slot the same role in every theme. Theme authors do not agree on those roles. Kanagawa draws keywords in oniViolet, which its base16 palette holds in base0E, while Gruvbox draws them in the red it holds in base08.

The yazi generator met the same problem:

1. Different themes have different "philosophies" for color assignment
2. Extended palette colors should be used when available
3. Algorithmic detection of theme characteristics improves output

## How the Generator Applies This

`SEMANTIC_COLORS` in `lib/neovim_highlights.py` holds one row per semantic color. Each row names the color, its extended key, and its base16 fallback:

```python
("comment", "syntax_comment", "base03"),
("error", "diagnostic_error", "base08"),
("added", "git_add", "base0B"),
```

`get_color` in `lib/generators/neovim.py` returns the extended key when the theme.yml sets it, and the base16 slot otherwise. The table covers the `syntax_*`, `diagnostic_*`, and `git_*` keys. A theme with no extended block still gets a complete colorscheme.

These three generated colors show the extended key winning:

- Kanagawa strings are springGreen (#98bb6c), not autumnGreen (#76946a)
- Rose-Pine strings are gold (#f6c177), not pine (#31748f)
- Gruvbox comments are gray (#928374), not dark3 (#665c54)
