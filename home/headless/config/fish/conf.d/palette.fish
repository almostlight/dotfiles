# Color palette as environment variables.
# Auto-sourced by fish from conf.d; exported so every process and
# config file (waybar, sway, rofi, scripts, ...) can use them.

set -gx PALETTE_THEME dark

# Base palette (shared by dark and light)
set -gx PALETTE_NAVY        \#111F3C  # navy
set -gx PALETTE_WHITE       \#F9F9F9  # white
set -gx PALETTE_GRAY        \#8D8F8F  # gray
set -gx PALETTE_BLACK       \#100C04  # black
set -gx PALETTE_GOLD        \#DFAE24  # gold
set -gx PALETTE_GOLD_LIGHT  \#FFCE5C  # light gold
set -gx PALETTE_STEEL       \#657694  # steel blue

# Accent colors — dark variant
set -gx PALETTE_RED         \#D06A5A
set -gx PALETTE_ORANGE      \#E8934A
set -gx PALETTE_GREEN       \#7CB36A
set -gx PALETTE_TEAL        \#52A89E
set -gx PALETTE_PURPLE      \#9B8AC4
set -gx PALETTE_MAGENTA     \#C77DA6

# Surfaces and text — dark variant
set -gx PALETTE_BG          \#080F1E  # main background (editor, terminal)
set -gx PALETTE_BG_PANEL    \#0C1730  # panels, sidebar
set -gx PALETTE_BG_HIGHLIGHT \#141F38 # line highlight
set -gx PALETTE_FG          \#F9F9F9  # main text
set -gx PALETTE_FG_MUTED    \#8D8F8F  # secondary text, comments
set -gx PALETTE_SELECTION   \#657694

# Accent colors — light variant (darkened for contrast on light bg)
set -gx PALETTE_LIGHT_RED     \#B03A2E
set -gx PALETTE_LIGHT_ORANGE  \#C06A1E
set -gx PALETTE_LIGHT_GREEN   \#4E7A3A
set -gx PALETTE_LIGHT_TEAL    \#2E7A70
set -gx PALETTE_LIGHT_PURPLE  \#6B5A9E
set -gx PALETTE_LIGHT_MAGENTA \#A0507A
set -gx PALETTE_LIGHT_GOLD    \#A87E1A
set -gx PALETTE_LIGHT_GOLD_LIGHT \#C99A2E
set -gx PALETTE_LIGHT_STEEL   \#4A5A78

# Surfaces and text — light variant
set -gx PALETTE_LIGHT_BG          \#F9F9F9
set -gx PALETTE_LIGHT_BG_PANEL    \#EFEFEF
set -gx PALETTE_LIGHT_BG_HIGHLIGHT \#E4E9F2
set -gx PALETTE_LIGHT_FG          \#111F3C
set -gx PALETTE_LIGHT_FG_MUTED    \#707272
set -gx PALETTE_LIGHT_SELECTION   \#C9D4E8
