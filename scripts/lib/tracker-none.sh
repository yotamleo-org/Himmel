#!/usr/bin/env bash
# tracker-none.sh — "no tracker" backend for the tracker seam.

_tracker_none_id_pattern() { :; }

_tracker_none_id_new() { _tracker_local_id_new "$@"; }

_tracker_none_get() { return 4; }
_tracker_none_title() { return 4; }
_tracker_none_transition() { return 0; }
_tracker_none_comment() { return 0; }
_tracker_none_link() { return 0; }
_tracker_none_sector() { return 4; }
_tracker_none_query() { return 0; }
