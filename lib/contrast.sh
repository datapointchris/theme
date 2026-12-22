#!/usr/bin/env bash
# Colors solved to a WCAG contrast ratio, for generators that draw a color pair
# the theme's author never tuned. Sourced by the shell generators, and run by
# neovim.py through bash. Outside lib/generators/ because every script there is
# read as a generator.
#
# Every solve blends in gamma sRGB, so a blend toward a tinted background pulls
# the hue toward it and a blend toward white loses chroma.

# A diff band is solved to a contrast ratio against the theme's own background,
# never blended by a fixed fraction. A fraction lands somewhere different on
# every palette, from invisible to opaque. The git pager and the editor both
# solve to these two, so they agree on how strong a diff band is on any theme.
DIFF_LINE_CONTRAST=1.45
DIFF_EMPHASIS_CONTRAST=2.2

# A background divides the contrast of every foreground drawn on it by its own
# contrast with the page. A comment at 2:1 on the page reads at 1:1 on a 2.2:1
# band, and the page's text on a bright search fill is lighter than the fill.
# So text on a solved band or a bright accent is solved too, to the contrast
# that body text needs.
TEXT_CONTRAST=4.5

_CONTRAST_AWK_FUNCTIONS='
  function chan(h, i) { return strtonum("0x" substr(h, i, 2)) }
  function lin(v,  c) { c = v / 255; return (c <= 0.03928) ? c / 12.92 : ((c + 0.055) / 1.055) ^ 2.4 }
  function lum(r, g, b) { return 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b) }
  function hexlum(h) { return lum(chan(h, 1), chan(h, 3), chan(h, 5)) }
  function ratio(l1, l2) { return (l1 > l2) ? (l1 + 0.05) / (l2 + 0.05) : (l2 + 0.05) / (l1 + 0.05) }
  # White or black, whichever contrasts more with a surface of this luminance.
  # The two contrasts multiply to 21, so the larger is never below 4.58:1 and a
  # push toward it always reaches TEXT_CONTRAST.
  function extreme(surface) { return (ratio(1, surface) >= ratio(0, surface)) ? 255 : 0 }
'

# The WCAG contrast ratio between two colors.
contrast_ratio() {
  awk -v a="${1#\#}" -v b="${2#\#}" "$_CONTRAST_AWK_FUNCTIONS"'
    BEGIN { printf "%.4f\n", ratio(hexlum(a), hexlum(b)) }'
}

# Blend accent toward bg until the result reaches target contrast against bg.
# The blend keeps at most cap of the accent (default 0.65), so a near-background
# accent can never produce an opaque slab, and a cap of 1 returns the accent
# itself when even it sits under the target.
band() {
  awk -v accent="${1#\#}" -v bg="${2#\#}" -v target="$3" -v cap="${4:-0.65}" "$_CONTRAST_AWK_FUNCTIONS"'
    BEGIN {
      ar = chan(accent, 1); ag = chan(accent, 3); ab = chan(accent, 5)
      br = chan(bg, 1);     bg_ = chan(bg, 3);    bb = chan(bg, 5)
      base = lum(br, bg_, bb)
      best = cap
      for (f = 0.02; f <= cap; f += 0.01) {
        r = ar * f + br * (1 - f); g = ag * f + bg_ * (1 - f); b = ab * f + bb * (1 - f)
        if (ratio(lum(r, g, b), base) >= target) { best = f; break }
      }
      r = ar * best + br * (1 - best); g = ag * best + bg_ * (1 - best); b = ab * best + bb * (1 - best)
      printf "#%02x%02x%02x\n", int(r + 0.5), int(g + 0.5), int(b + 0.5)
    }'
}

# The background of a changed line. Usage: diff_line_band <accent> <page background>
diff_line_band() {
  band "$1" "$2" "$DIFF_LINE_CONTRAST"
}

# The background of the characters that differ inside a changed line.
# Usage: diff_emphasis_band <accent> <page background>
diff_emphasis_band() {
  band "$1" "$2" "$DIFF_EMPHASIS_CONTRAST"
}

# Push text toward the surface's extreme until it reads at TEXT_CONTRAST on that
# surface. Each candidate is rounded before it is measured, so the check is on
# the color actually emitted. Text already there comes back unchanged.
legible() {
  awk -v text="${1#\#}" -v surface="${2#\#}" -v target="$TEXT_CONTRAST" "$_CONTRAST_AWK_FUNCTIONS"'
    BEGIN {
      tr = chan(text, 1); tg = chan(text, 3); tb = chan(text, 5)
      base = hexlum(surface)
      toward = extreme(base)
      r = toward; g = toward; b = toward
      for (f = 0; f < 1; f += 0.02) {
        cr = int(toward * f + tr * (1 - f) + 0.5)
        cg = int(toward * f + tg * (1 - f) + 0.5)
        cb = int(toward * f + tb * (1 - f) + 0.5)
        if (ratio(lum(cr, cg, cb), base) >= target) { r = cr; g = cg; b = cb; break }
      }
      printf "#%02x%02x%02x\n", r, g, b
    }'
}

# The theme's text or background color, whichever lies toward the surface's
# extreme, made legible on that surface. For text on a fill as bright as an
# accent, where the theme's own text may be the farther of the two.
# Usage: text_on <surface> <text> <page background>
text_on() {
  local start
  start=$(awk -v surface="${1#\#}" -v text="${2#\#}" -v bg="${3#\#}" "$_CONTRAST_AWK_FUNCTIONS"'
    BEGIN {
      text_is_lighter = hexlum(text) >= hexlum(bg)
      wants_lighter = extreme(hexlum(surface)) == 255
      print "#" ((text_is_lighter == wants_lighter) ? text : bg)
    }')
  legible "$start" "$1"
}
