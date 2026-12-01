#!/bin/zsh -f
# AiTerm hook command schema: 1. The endpoint and route are explicit installed arguments.
source "${0:A:h}/hook-transport.sh" || exit 1
aiterm_post "$1" "$2" "${3:-2}"
