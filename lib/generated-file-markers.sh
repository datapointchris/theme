#!/usr/bin/env bash
# shellcheck disable=SC2034  # every name here is read by the files that source it
# The lines a generator writes so that an apply can find its output again, in a
# file the user or the app also edits. The generator that writes each line and
# the apply that reads it back both source this file, so the two agree by
# construction rather than by two hand-typed copies.

# sioyek: the managed block apply_sioyek splices into prefs_user.config.
SIOYEK_MANAGED_BLOCK_BEGIN="# >>> theme tool (managed) - do not edit between markers <<<"
SIOYEK_MANAGED_BLOCK_END="# <<< theme tool (managed) <<<"

# userChrome.css: the header naming the theme a browser profile carries, written
# as USERCHROME_THEME_HEADER_PREFIX, the display name, then the suffix.
USERCHROME_THEME_HEADER_PREFIX="/* Theme: "
USERCHROME_THEME_HEADER_SUFFIX=" */"
