#!/usr/bin/env bash
# The check for ImageMagick, for whatever is about to run its convert command.
# Outside lib/generators/ because every script there is read as a generator.

# Two lines, because an apply or a rotate relays only a generator's last two.
require_imagemagick_convert() {
  command -v convert &>/dev/null && return 0
  echo "Error: ImageMagick's convert command not found." >&2
  echo "Install ImageMagick with your package manager, for example: brew install imagemagick" >&2
  return 1
}
