# Yazi Theme Generator - Algorithmic Rules

## Discovery Summary

Through deep analysis of hand-crafted yazi themes, we discovered that color selection
follows **three distinct philosophies**, not random hardcoding.

## The Three Philosophies

### 1. Cool Accent (Gruvbox-style)

Uses blue/cyan/purple palette for a softer, less aggressive look.

| Semantic Role | Color Slot | Rationale |
| --- | --- | --- |
| cwd | BASE0D (blue) | Navigation = blue |
| marker_copied | BASE0C (cyan) | Positive = cool cyan |
| marker_cut | BASE0E (purple) | Negative = muted purple (not red!) |
| marker_marked | BASE0D (blue) | Consistent with cwd |
| mode_normal | ANSI_WHITE (gray) | Neutral, non-distracting |
| perm_read | BASE0B (green) | Unix tradition |
| perm_exec | BASE0B (green) | Same as read |
| notify_info | BASE0C (cyan) | Cool info color |
| notify_warn | BASE07 (white) | Not yellow! |
| notify_error | BASE0E (purple) | Soft error, not red |

### 2. Warm Semantic (Kanagawa-style)

Uses yellow/green/red with bright variants for traditional semantic meaning.

| Semantic Role | Color Slot | Rationale |
| --- | --- | --- |
| cwd | ANSI_BRIGHT_YELLOW | Highlight/attention |
| marker_copied | ANSI_BRIGHT_GREEN | Positive = green |
| marker_cut | BASE08 (red) | Negative = red |
| marker_marked | BASE0E (purple) | Accent |
| mode_normal | BASE0D (blue) | Standard mode color |
| perm_read | ANSI_BRIGHT_YELLOW | Informational |
| perm_exec | ANSI_BRIGHT_CYAN | Action/flow |
| notify_info | ANSI_BRIGHT_GREEN | Positive |
| notify_warn | ANSI_BRIGHT_YELLOW | Caution |
| notify_error | BASE08 (red) | Danger |

### 3. Signature (Rose-Pine-style)

Uses theme's brand/named colors for distinctive identity.

| Semantic Role | Color Slot | Rationale |
| --- | --- | --- |
| cwd | BASE0C (foam) | Theme's cyan |
| marker_copied | BASE09 (gold) | Theme's positive color |
| marker_cut | BASE08 (love) | Theme's negative color |
| marker_marked | BASE0C (foam) | Consistent with cwd |
| mode_normal | **BASE0A (rose)** | SIGNATURE COLOR! |
| perm_read | BASE09 (gold) | Theme's positive |
| perm_exec | BASE0C (foam) | Theme's action |
| notify_info | BASE0C (foam) | Calm info |
| notify_warn | BASE09 (gold) | Warm warning |
| notify_error | BASE08 (love) | Theme's danger |
| filetype_dirs | BASE07 (muted) | Directories blend in |

## Key Algorithmic Rules

### Rule 1: Brightness Selection

```bash
For themes with ANSI_BRIGHT_* variants:
  IF is_brighter(ANSI_BRIGHT_X, BASE0X, threshold=5):
    use ANSI_BRIGHT_X for positive elements
  ELSE:
    use BASE0X
```

### Rule 2: Philosophy Detection

The generator reads a theme's philosophy from its colors and never from its name, so a theme
nobody has seen gets one too. The `detect_*` functions in `lib/generators/yazi.sh` hold the tests.

### Rule 3: Universal Semantic Overrides

```text
perm_write = ALWAYS BASE08 (red family)
filetype_archives = ALWAYS BASE08 (red family)
These are UNIVERSAL regardless of philosophy.
```

### Rule 4: Contrast Hierarchy

```yaml
marker_selected = HIGHEST contrast available
  cool: BASE07 (brightest white)
  signature: BASE0C (theme's highlight)
  warm: BASE09 (orange - stands out)

tab_active > tab_inactive (one layer darker)
tab_inactive = BASE02 (always)
```

## Extended Palette Handling

Some themes use extended palette colors not in base16:

| Theme | Extended Color | Used For |
| --- | --- | --- |
| Kanagawa | waveRed (#e46876) | marker_cut |
| Kanagawa | peachRed (#ff5d62) | perm_write |
| Rose-Pine | darker love (#B4637A) | marker_cut (muted) |

**Algorithmic approximation**: When extended colors aren't available:

- marker_cut fallback: BASE08
- The result is slightly different but semantically equivalent

## Match Rates Achieved

| Theme | Hand-Crafted Elements | Algorithmic Match |
| --- | --- | --- |
| Gruvbox | 20 | 20/20 (100%) |
| Kanagawa | 21 | 20/21 (95%) |
| Rose-Pine | 19 | 16/19 (84%) |

Rose-Pine has lower match because it uses a **darkened love variant** (#B4637A)
which is L-13%, S-40% compared to standard love (#eb6f92). This transformation
could be algorithmically computed but requires theme-specific knowledge.

## Implementation

The generator is `lib/generators/yazi.sh`. Its `select_*` functions choose the color for each
element. The tables above record what the hand-crafted flavors do. Where a table and a `select_*`
function differ, the function decides the generated color.

This approach:

- Works for ANY theme, not just known ones
- Produces consistent, intentional color choices
- Respects each theme's design philosophy
- Avoids hardcoding individual hex values
