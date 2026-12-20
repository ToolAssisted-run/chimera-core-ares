#!/bin/sh
# The equivalence gate: every leg compares the reference against the sandbox, or
# the sandbox against itself across a savestate, and says what it compared.
#
#   ./waterbox/run-gate.sh
#
# Needs both builds:
#   meson setup build/meson-native -Dwaterbox=true -Dminibox_dir=<miniBox>
#   ninja -C build/meson-native
#   ./waterbox/setup-guest.sh && ninja -C build/meson-guest
#
# Content is tests/content/ - public domain and permissively licensed test ROMs,
# so this runs anywhere, including a CI runner with nothing licensed on it.
set -eu
here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/.." && pwd)"

native="$root/build/meson-native/waterbox/run-native"
runwbx="$root/build/meson-native/waterbox/run-wbx"
genmachines="$root/build/meson-native/waterbox/gen-machines"
wbx="$root/build/meson-guest/waterbox/core.wbx"
content="$root/tests/content"

for f in "$native" "$runwbx" "$genmachines" "$wbx"; do
	[ -f "$f" ] || { echo "missing $f - see the header of this script" >&2; exit 1; }
done

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

pass=0
fail=0

say_pass() { echo "PASS $1"; pass=$((pass + 1)); }
say_fail() { echo "FAIL $1"; echo "     $2"; fail=$((fail + 1)); }

# Runs the reference and the sandbox over the same machine, ROM and options, and
# requires every digest to agree. The sandbox gets a work dir holding the ROM
# under the name its slot map gives, and the settings a project would carry.
# A machine that needs a console BIOS is skipped when the developer has not put
# one in tests/firmware/ - it is not this repository's to carry. `firmware_for`
# echoes the file, or nothing.
# Content a developer may have and this repository may not carry. tests/local/
# is gitignored, exactly as tests/firmware/ is: a leg that needs a commercial
# ROM runs for whoever owns one and is skipped everywhere else, which is the
# only honest way to gate a machine whose only content is somebody's property.
# `local_content <machine>` echoes the first file for it, or nothing.
#
# A medium is not always ONE file. A disc is a cue sheet naming a track file
# per track, and the sheet alone loads nothing; the whole set has to travel
# together. So a machine whose content is a disc puts the set in a DIRECTORY
# under tests/local/<machine>/, and this echoes the directory. Everything
# downstream asks `is_dir` rather than assuming a file.
local_content() {
	dir="$root/tests/local/$1"
	[ -d "$dir" ] || return 0
	for f in "$dir"/*; do
		[ -e "$f" ] && { echo "$f"; return 0; }
	done
	return 0
}

# Which file in a medium directory is the one to hand the machine: the cue
# sheet or the CHD, never a track. A directory holding neither is not a medium.
medium_in_dir() {
	for f in "$1"/*.cue "$1"/*.chd; do
		[ -f "$f" ] && { basename "$f"; return 0; }
	done
	return 0
}

# What goes in a slot on the CARTRIDGE, when the developer has one: a
# Satellaview memory pack, a Sufami Turbo minicart, a Game Boy cartridge for a
# Super Game Boy. tests/local/<machine>-sub/ holds it, beside the base cartridge
# in tests/local/<machine>/, because it is a second file rather than a second
# machine. A Sufami Turbo takes two minicarts: the first file (in name order)
# goes into slot A, a second into slot B. One a line.
local_subcart() {
	dir="$root/tests/local/$1-sub"
	[ -d "$dir" ] || return 0
	n=0
	for f in "$dir"/*; do
		[ -f "$f" ] || continue
		echo "$f"
		n=$((n + 1))
		[ "$n" -lt 2 ] || return 0
	done
	return 0
}

# The same legs, on content only the developer has. `setup_work` takes a name
# inside tests/content, so this copies the file in and calls the leg by hand.
# with_local_as names the CONTENT separately from the machine: a Satellaview is
# a Super Famicom with a particular cartridge in it, not a machine of its own, so
# its content lives in tests/local/BSX/ and runs on SFC. `with_local` is the
# ordinary case where the two are the same name.
with_local() {
	wl_kind="$1"; wl_id="$2"; shift 2
	with_local_as "$wl_kind" "$wl_id" "$wl_id" "$@"
}

with_local_as() {
	kind="$1"; contentid="$2"; id="$3"; shift 3
	rom="$(local_content "$contentid")"
	if [ -z "$rom" ]; then
		echo "SKIP $contentid $kind (nothing in tests/local/$contentid)"
		return
	fi
	name="$contentid"
	# A link rather than a copy: a disc image is hundreds of megabytes and
	# gets copied again into the work dir below.
	rm -rf "$content/.local-$name"
	ln -s "$rom" "$content/.local-$name"
	case "$kind" in
		compare) compare "$name local" "$id" ".local-$name" "$@" ;;
		rerecord) rerecord "$name local" "$id" ".local-$name" "$@" ;;
		discipline) input_discipline "$name local" "$id" ".local-$name" "$@" ;;
		rewind) rewind "$name local" "$id" ".local-$name" "$@" ;;
	esac
	rm -rf "$content/.local-$name"
	contentid=""
}

firmware_for() {
	case "$1" in
		GB)  echo "$root/tests/firmware/gbBoot" ;;
		GBC) echo "$root/tests/firmware/gbcBoot" ;;
		WS)  echo "$root/tests/firmware/wsBoot" ;;
		WSC) echo "$root/tests/firmware/wscBoot" ;;
		ZXS) echo "$root/tests/firmware/zxsBios" ;;
		GBA) echo "$root/tests/firmware/gbaBios" ;;
		CV)  echo "$root/tests/firmware/cvBios" ;;
		MSX) echo "$root/tests/firmware/msxBios" ;;
		MSX2) echo "$root/tests/firmware/msx2Main" ;;
		SFC) echo "$root/tests/firmware/sfcIpl" ;;
		N64DD) echo "$root/tests/firmware/n64ddIpl" ;;
		32X) echo "$root/tests/firmware/m32xVector" ;;
		MCD) echo "$root/tests/firmware/megaCdBios" ;;
		MCD32X) echo "$root/tests/firmware/megaCdBios" ;;
		PCECD) echo "$root/tests/firmware/pceSystemCard" ;;
		PS1) echo "$root/tests/firmware/ps1Bios" ;;
		NGP) echo "$root/tests/firmware/ngpBios" ;;
		NGPC) echo "$root/tests/firmware/ngpcBios" ;;
	esac
}

# A machine may need MORE than one BIOS file - the 32X wants a boot ROM for each
# of its two SH-2s besides the vector table, an MSX2 a sub ROM besides its main
# one. `firmware_for` names the first; this names the rest, and setup_work mounts
# all of them under the ids waterbox/machines.h declares.
extra_firmware_for() {
	case "$1" in
		32X)  echo "$root/tests/firmware/m32xBootM $root/tests/firmware/m32xBootS" ;;
		MSX2) echo "$root/tests/firmware/msx2Sub" ;;
		MCD32X) echo "$root/tests/firmware/m32xVector $root/tests/firmware/m32xBootM $root/tests/firmware/m32xBootS" ;;
	esac
}

# A run that produced no digest proves nothing, and two of them prove nothing
# TWICE - which is worse, because the leg passes. It happened: the Game Boy's
# boot ROM stopped being carried in the package, every Game Boy leg started
# failing to init, and the gate went on reporting PASS because both halves
# failed identically. A digest is a line of key/value pairs; anything else is
# not an answer.
is_digest() {
	case "$1" in
		*video\ *audio\ *memory\ *state\ *) return 0 ;;
		*) return 1 ;;
	esac
}

# Where the REFERENCE is pointed at a piece of content. A file is itself; a
# directory is the cue sheet or CHD inside it.
native_rom() {
	if [ -d "$content/$1" ]; then
		m="$(medium_in_dir "$content/$1")"
		[ -n "$m" ] && echo "$content/$1/$m"
	else
		echo "$content/$1"
	fi
}

# The arguments the reference needs, and the file the sandbox must mount.
# Sets $workrom to the name the medium has inside the work dir, which is what
# the slot map records and what the reference is handed.
setup_work() {
	id="$1"; rom="$2"
	rm -rf "$work/w"; mkdir -p "$work/w"
	workrom=""
	if [ "$rom" = "-" ]; then
		# a machine that starts with nothing in its drive - a PlayStation
		# reaching its BIOS shell, which needs no content at all
		printf '{}' > "$work/w/slots"
	elif [ -d "$content/$rom" ]; then
		# A disc: the cue sheet AND every track it names. run-wbx mounts each
		# regular file in the work dir under its own basename, which is exactly
		# how the sheet refers to its tracks, so the set travels whole and the
		# medium keeps its real name rather than becoming "rom".
		workrom="$(medium_in_dir "$content/$rom")"
		[ -n "$workrom" ] || return 1
		for f in "$content/$rom"/*; do
			# linked, not copied: a disc image is hundreds of megabytes and
			# every leg would otherwise pay for it twice
			[ -f "$f" ] && ln -s "$(cd "$(dirname "$f")" && pwd)/$(basename "$f")" "$work/w/$(basename "$f")"
		done
		printf '{"rom":["%s"]}' "$workrom" > "$work/w/slots"
	else
		workrom="rom"
		cp "$content/$rom" "$work/w/rom"
		printf '{"rom":["rom"]}' > "$work/w/slots"
	fi
	# A second file for a slot on the cartridge. Mounted under its own name and
	# named in the slot map, exactly as the medium is; $nativesub is the path
	# the reference is handed.
	nativesub=""
	nativesub2=""
	subs="$(local_subcart "${contentid:-$id}")"
	if [ -n "$subs" ] && [ "$rom" != "-" ]; then
		names=""
		while IFS= read -r sub; do
			cp "$sub" "$work/w/$(basename "$sub")"
			if [ -z "$nativesub" ]; then nativesub="$sub"; else nativesub2="$sub"; fi
			names="$names${names:+,}\"$(basename "$sub")\""
		done <<EOF_SUBS
$subs
EOF_SUBS
		printf '{"rom":["%s"],"subcart":[%s]}' "$workrom" "$names" > "$work/w/slots"
	fi
	# $extra_settings: more of the project's settings, as JSON members after a comma
	printf '{"machine":"%s"%s}' "$(echo "$id" | tr 'A-Z' 'a-z')" "${extra_settings:-}" > "$work/w/settings"
	fw="$(firmware_for "$id")"
	nativefw=""
	if [ -n "$fw" ]; then
		[ -f "$fw" ] || return 1
		# mounted under the id the package declares, which is what the guest opens
		cp "$fw" "$work/w/$(basename "$fw")"
		nativefw="$fw"
		for extra in $(extra_firmware_for "$id"); do
			[ -f "$extra" ] || return 1
			cp "$extra" "$work/w/$(basename "$extra")"
		done
	fi
	return 0
}

compare() {
	leg="$1"; id="$2"; rom="$3"; shift 3
	if ! setup_work "$id" "$rom"; then
		echo "SKIP $leg (no console BIOS in tests/firmware)"
		return
	fi
	set -- "$@"
	[ "$rom" = "-" ] || set -- "$@" --rom "$work/w/$workrom"
	[ -z "$nativesub" ] || set -- "$@" --subrom "$nativesub"
	[ -z "$nativesub2" ] || set -- "$@" --subrom "$nativesub2"
	[ -z "$nativefw" ] || set -- "$@" --firmware "$nativefw"
	a="$("$native" --machine "$id" --quiet "$@" | tail -1)"
	b="$("$runwbx" "$wbx" "$work/w" --machine "$id" --quiet "$@" | tail -1)"
	if ! is_digest "$a" || ! is_digest "$b"; then
		say_fail "$leg (native == sandbox)" "a run produced no digest:
     native  $a
     sandbox $b"
		return
	fi
	if [ "$a" = "$b" ]; then
		say_pass "$leg (native == sandbox)"
		echo "     $a"
	else
		say_fail "$leg (native == sandbox)" "native  $a
     sandbox $b"
	fi
}

# What a memory tool is offered (chimera#288). A Nintendo 64 published every
# memory twice: as a block (ares' storage, each 32-bit word's bytes swapped)
# and as a bus of the same name (the console's own order), so RDRAM was listed
# twice and the two disagreed. The blocks are hidden now and the buses come in
# the blocks' order. The run's ReadBus must give what PeekBus gives, and the
# list must name each memory once, starting with $4 when that is given.
memories() {
	leg="$1"; id="$2"; rom="$3"; first="$4"; shift 4
	if ! setup_work "$id" "$rom"; then
		echo "SKIP $leg (no console BIOS in tests/firmware)"
		return
	fi
	out="$("$runwbx" "$wbx" "$work/w" --machine "$id" --quiet --check-memories "$@" 2>&1)"
	rc=$?
	list="$(printf '%s\n' "$out" | grep '^memories:')"
	if [ $rc -ne 0 ] || [ -z "$list" ]; then
		say_fail "$leg (each memory listed once, ReadBus == PeekBus)" "$(printf '%s\n' "$out" | grep -v '^ ' | tail -5)"
		return
	fi
	case "$list" in
	"memories: $first"*)
		say_pass "$leg (each memory listed once, ReadBus == PeekBus)"
		echo "     $list" ;;
	*)
		say_fail "$leg (each memory listed once, ReadBus == PeekBus)" "the first memory is not $first:
     $list" ;;
	esac
}

# The same, but the sandbox saves and reloads the WHOLE machine before every
# frame. Anything of the machine living outside the arena shows up here.
rerecord() {
	leg="$1"; id="$2"; rom="$3"; shift 3
	if ! setup_work "$id" "$rom"; then
		echo "SKIP $leg (no console BIOS in tests/firmware)"
		return
	fi
	a="$("$runwbx" "$wbx" "$work/w" --machine "$id" --quiet "$@" | tail -1)"
	b="$("$runwbx" "$wbx" "$work/w" --machine "$id" --quiet --rerecord "$@" | tail -1)"
	if ! is_digest "$a" || ! is_digest "$b"; then
		say_fail "$leg (survives a savestate every frame)" "a run produced no digest:
     straight  $a
     rerecord  $b"
		return
	fi
	if [ "$a" = "$b" ]; then
		say_pass "$leg (survives a savestate every frame)"
	else
		say_fail "$leg (survives a savestate every frame)" "straight  $a
     rerecord  $b"
	fi
}

# A machine that is told the same thing twice must not notice, and a machine put
# back to a frame it has already left must be the machine that left it.
#
# These two go together because the bug they were written for needed both. A
# frontend pushes a button only when it CHANGES, and after loading a state it
# pushes every one again, because the state rewrote what the guest believed was
# held. ares presses the Neo Geo Pocket's power button itself - the BIOS halts
# and the CPU presses it on the user's behalf - so that resend landed on top of
# the machine's own value and asserted the power NMI. Twelve kilobytes of RAM
# diverged one frame later.
#
# The old rerecord leg could not see it: it pushes every button every frame, so
# a resend is nothing new, and it reloads the SAME frame, so state a savestate
# leaves out still holds the right value. --set-on-change is the frontend's
# discipline and --rewind-at goes back to a frame the machine has left.
input_discipline() {
	leg="$1"; id="$2"; rom="$3"; shift 3
	if ! setup_work "$id" "$rom"; then
		echo "SKIP $leg (no console BIOS in tests/firmware)"
		return
	fi
	a="$("$runwbx" "$wbx" "$work/w" --machine "$id" --quiet "$@" | tail -1)"
	b="$("$runwbx" "$wbx" "$work/w" --machine "$id" --quiet --set-on-change "$@" | tail -1)"
	if ! is_digest "$a" || ! is_digest "$b"; then
		say_fail "$leg (told twice is told once)" "a run produced no digest:
     every frame $a
     on change   $b"
		return
	fi
	if [ "$a" = "$b" ]; then
		say_pass "$leg (told twice is told once)"
	else
		say_fail "$leg (told twice is told once)" "every frame $a
     on change   $b"
	fi
}

rewind() {
	leg="$1"; id="$2"; rom="$3"; at="$4"; shift 4
	if ! setup_work "$id" "$rom"; then
		echo "SKIP $leg (no console BIOS in tests/firmware)"
		return
	fi
	a="$("$runwbx" "$wbx" "$work/w" --machine "$id" --quiet --set-on-change "$@" | tail -1)"
	b="$("$runwbx" "$wbx" "$work/w" --machine "$id" --quiet --set-on-change --rewind-at "$at" "$@" | tail -1)"
	if ! is_digest "$a" || ! is_digest "$b"; then
		say_fail "$leg (goes back to a frame it left)" "a run produced no digest:
     straight $a
     rewound  $b"
		return
	fi
	if [ "$a" = "$b" ]; then
		say_pass "$leg (goes back to a frame it left)"
	else
		say_fail "$leg (goes back to a frame it left)" "straight $a
     rewound  $b"
	fi
}

# Two runs of the same thing have to be the same machine. Real hardware powers
# on with random memory and ares models that from the host's entropy unless it
# is told not to; without the pin this leg fails and every movie is
# unreproducible. The STATE digest is what catches it - the picture agreed
# perfectly while the machine did not.
deterministic() {
	leg="$1"; id="$2"; rom="$3"; shift 3
	fw="$(firmware_for "$id")"
	set -- "$@"
	[ "$rom" = "-" ] || set -- "$@" --rom "$(native_rom "$rom")"
	if [ -n "$fw" ]; then
		[ -f "$fw" ] || { echo "SKIP $leg (no console BIOS in tests/firmware)"; return; }
		set -- "$@" --firmware "$fw"
	fi
	a="$("$native" --machine "$id" --quiet "$@" | tail -1)"
	b="$("$native" --machine "$id" --quiet "$@" | tail -1)"
	if ! is_digest "$a" || ! is_digest "$b"; then
		say_fail "$leg is the same machine twice running" "a run produced no digest:
     first   $a
     second  $b"
		return
	fi
	if [ "$a" = "$b" ]; then
		say_pass "$leg is the same machine twice running"
	else
		say_fail "$leg is the same machine twice running" "first   $a
     second  $b"
	fi
}

echo "== the guest is sandbox-clean =="
mb="${MINIBOX_DIR:-$HOME/chimera/extern/chimera-common-minibox}"
if [ -x "$mb/source/guest/check-wbx.sh" ]; then
	if out="$("$mb/source/guest/check-wbx.sh" "$wbx" 2>&1)"; then
		say_pass "check-wbx"
		echo "     $out"
	else
		say_fail "check-wbx" "$out"
	fi
else
	echo "SKIP check-wbx (no miniBox at $mb)"
fi

echo
echo "== every machine is what ares says it is =="
# The order of a controller's buttons IS the wire format a movie records, so it
# is generated from the emulator rather than typed. This leg rebuilds every
# machine, asks ares what it is made of, and fails if the committed declaration
# has moved - which is also how it proves all of them still build.
"$genmachines" "$root/tests/firmware" > "$work/machines.json"
if out="$(python3 "$here/gen-config.py" --check --against "$work/machines.json" 2>&1)"; then
	say_pass "the declared machines match ares"
	echo "     $out"
else
	say_fail "the declared machines match ares" "$out"
fi

echo
echo "== the machine is the same in both flavours =="
# 130 frames is past the Nintendo 64's boot ROM, which takes about ninety, and
# into the part where the game has drawn something.
compare "N64 helloworld-cpu" N64 helloworld-cpu.n64 --frames 130
compare "N64 helloworld-rdp" N64 helloworld-rdp.n64 --frames 130
compare "N64 input-cpu"      N64 input-cpu.n64      --frames 200
compare "N64 input, A held and the stick over" N64 input-cpu.n64 --frames 200 --hold "P1 Gamepad A" --stick 100 -60

# What helloworld-rdp shows at frame 130: five lines of text, four on coloured
# bars, over the yellow it clears the screen to. drawn_pixels counts what is
# neither that yellow nor the border; a renderer that drew no letter leaves 0
# (angrylion draws 10466).
drawn_pixels() {
	python3 - "$1" 2> /dev/null <<'PYEOF'
import sys
px = open(sys.argv[1], 'rb').read().split(b'\n', 3)[3]
n = 0
for i in range(0, len(px) - 2, 3):
    r, g, b = px[i], px[i + 1], px[i + 2]
    if r > 200 and g > 200 and b < 80: continue    # the yellow background
    if r < 16 and g < 16 and b < 16: continue      # the border
    n += 1
print(n)
PYEOF
}

# And Vulkan draws them. The letters take their alpha from the LOD fraction in
# one-cycle mode, which paraLLEl-RDP never worked out there (patch 0044): every
# run agreed with every other, the leg above passed, and none drew a letter.
setup_work N64 helloworld-rdp.n64
"$runwbx" "$wbx" "$work/w" --machine N64 --quiet --frames 131 --dump-frame 130 --dump-to "$work/vulkan.ppm" > /dev/null 2>&1 || true
drawn="$(drawn_pixels "$work/vulkan.ppm")"
if [ "${drawn:-0}" -ge 5000 ]; then
	say_pass "N64 helloworld-rdp, Vulkan: the text and its bars are drawn ($drawn pixels)"
else
	say_fail "N64 helloworld-rdp, Vulkan: the text and its bars are drawn" "${drawn:-no picture} pixels besides the yellow and the border (want 5000 or more)"
fi

# The Nintendo 64 runs on ares' recompilers by default and on its interpreters
# when the project's n64Cpu setting says so (chimera#315); the legs above are the
# recompiler's. The interpreter must still be the same machine in both flavours,
# and the two choices must really be two machines: a setting that reached
# nothing would leave them the same.
extra_settings=',"n64Cpu":"interpreter"'
compare "N64 input-cpu, interpreter" N64 input-cpu.n64 --frames 200 --interpreter
extra_settings=""
recompiled="$("$native" --machine N64 --quiet --rom "$content/input-cpu.n64" --frames 200 | tail -1)"
interpreted="$("$native" --machine N64 --quiet --rom "$content/input-cpu.n64" --frames 200 --interpreter | tail -1)"
if is_digest "$recompiled" && is_digest "$interpreted" && [ "$recompiled" != "$interpreted" ]; then
	say_pass "N64 CPU setting: the recompiler and the interpreter are two machines"
else
	say_fail "N64 CPU setting: the recompiler and the interpreter are two machines" "recompiler  $recompiled
     interpreter $interpreted"
fi

# The Software renderer (chimera#481): angrylion's rasteriser draws in
# paraLLEl-RDP's place when the project's renderer setting is "software".
# Chimera offers no Vulkan bridge to such a project, so the sandbox here is
# offered none either (CHIMERA_GPU=0): Software must start without one.
export CHIMERA_GPU=0
extra_settings=',"renderer":"software"'
compare  "N64 helloworld-rdp, Software" N64 helloworld-rdp.n64 --frames 130 --software-rdp
rerecord "N64 helloworld-rdp, Software" N64 helloworld-rdp.n64 --frames 130 --software-rdp
rewind   "N64 helloworld-rdp, Software" N64 helloworld-rdp.n64 100 --frames 130 --software-rdp
# And it draws (drawn_pixels, above).
setup_work N64 helloworld-rdp.n64
"$runwbx" "$wbx" "$work/w" --machine N64 --quiet --frames 131 --dump-frame 130 --dump-to "$work/software.ppm" > /dev/null 2>&1 || true
drawn="$(drawn_pixels "$work/software.ppm")"
if [ "${drawn:-0}" -ge 5000 ]; then
	say_pass "N64 helloworld-rdp, Software: the text and its bars are drawn ($drawn pixels)"
else
	say_fail "N64 helloworld-rdp, Software: the text and its bars are drawn" "${drawn:-no picture} pixels besides the yellow and the border (want 5000 or more)"
fi
# The two renderers are meant to draw the same RDP: here, pixel for pixel.
if [ -s "$work/vulkan.ppm" ] && cmp -s "$work/vulkan.ppm" "$work/software.ppm"; then
	say_pass "N64 helloworld-rdp: Vulkan and Software draw the same picture"
else
	say_fail "N64 helloworld-rdp: Vulkan and Software draw the same picture" "$(cmp "$work/vulkan.ppm" "$work/software.ppm" 2>&1 | head -1)"
fi
unset CHIMERA_GPU
extra_settings=""

# The save data slot takes the files Export Save Data writes, and the files ares
# writes: save.ram, save.eeprom and save.flash. It took .fla but not .flash, so
# a Flash save exported here, or saved by ares itself, could not be put back
# (chimera#313).
missing="$(python3 - "$here/file_slots.json" "$here/machine.cpp" <<'PYEOF'
import json, re, sys
formats = next(s["formats"] for s in json.load(open(sys.argv[1]))["slots"] if s["id"] == "savedata")
exported = set(re.findall(r'return "save\.(\w+)";', open(sys.argv[2]).read()))
print(" ".join(sorted(e for e in exported if e not in formats)))
PYEOF
)"
if [ -z "$missing" ]; then
	say_pass "N64 save data: the slot takes every kind of file Export Save Data writes (.ram, .eeprom, .flash)"
else
	say_fail "N64 save data: the slot takes every kind of file Export Save Data writes" "not taken: $missing"
fi

# A cartridge's save chip, filled from the project's save data and handed out
# again by Export Save Data. ares holds the chip a 32-bit word at a time in the
# host's byte order; the file is in the order ares reads and writes, and a save
# that went in and came out reversed, or never went in, fails here. The
# cartridge is the hello-world ROM with a homebrew header that asks for a 512
# byte EEPROM (bytes 0x3C-0x3D "ED", save type 1 in 0x3F's top four bits), so
# this needs nothing that is not ours.
save_chip() {
	sw="$work/save"
	rm -rf "$sw"; mkdir -p "$sw"
	python3 - "$content/helloworld-cpu.n64" "$sw/rom" "$sw/game.eep" "$sw/short.eep" <<'PYEOF'
import sys
rom = bytearray(open(sys.argv[1], "rb").read())
rom[0x3C:0x3E] = b"ED"
rom[0x3F] = 0x10
open(sys.argv[2], "wb").write(rom)
save = bytes((i * 7 + 3) & 0xFF for i in range(512))
open(sys.argv[3], "wb").write(save)
open(sys.argv[4], "wb").write(save[:511])
PYEOF
	printf '{"machine":"n64"}' > "$sw/settings"
	printf '{"rom":["rom"],"savedata":["game.eep"]}' > "$sw/slots"
	"$native" --machine N64 --rom "$sw/rom" --save-in "$sw/game.eep" --quiet --frames 2 \
		--save-out "$sw/native.out" > /dev/null 2>&1 || true
	"$runwbx" "$wbx" "$sw" --machine N64 --quiet --frames 2 --save-out "$sw/sandbox.out" > /dev/null 2>&1 || true
	if cmp -s "$sw/game.eep" "$sw/native.out" && cmp -s "$sw/game.eep" "$sw/sandbox.out"; then
		say_pass "N64 save data: the project's save is in the chip at power-on and exports as it came (native and sandbox)"
	else
		say_fail "N64 save data: the project's save is in the chip at power-on and exports as it came (native and sandbox)" \
			"native $(cmp "$sw/game.eep" "$sw/native.out" 2>&1 | head -1); sandbox $(cmp "$sw/game.eep" "$sw/sandbox.out" 2>&1 | head -1)"
	fi
	printf '{"rom":["rom"],"savedata":["short.eep"]}' > "$sw/slots"
	why="$("$runwbx" "$wbx" "$sw" --machine N64 --quiet --frames 2 2>&1)" || true
	if echo "$why" | grep -q "error.save_size[^a-z].*[^0-9]512"; then
		say_pass "N64 save data: a save of the wrong size is refused, and says why"
	else
		say_fail "N64 save data: a save of the wrong size is refused, and says why" "$(echo "$why" | tail -1)"
	fi
}
save_chip

# The same, through a game: Super Mario 64 in tests/local/N64. It writes its
# EEPROM when the sound mode is changed on the file select: Start at the Mario
# head, the hand to STEREO and A, the hand to MONO and A. The export must be in
# the game's own order (its save files are tagged "DA" and its menu "HI"), and
# a new run that starts from it must show MONO where it showed STEREO.
sm64="$(ls "$root/tests/local/N64/"*"Mario 64"* 2> /dev/null | head -1)"
if [ -n "$sm64" ]; then
	mw="$work/sm64"
	rm -rf "$mw"; mkdir -p "$mw"
	cp "$sm64" "$mw/rom"
	printf '{"machine":"n64"}' > "$mw/settings"
	printf '{"rom":["rom"]}' > "$mw/slots"
	box() { "$runwbx" "$wbx" "$mw" --machine N64 --quiet "$@" > /dev/null 2>&1; }
	box --frames 900 --press 650:5 "P1 Gamepad Start" --state-out "$mw/0.state" &&
	box --frames 40 --stick 60 -60 --state-in "$mw/0.state" --state-out "$mw/1.state" &&
	box --frames 16 --stick 60 45 --state-in "$mw/1.state" --state-out "$mw/2.state" &&
	box --frames 90 --press 5:4 "P1 Gamepad A" --state-in "$mw/2.state" --state-out "$mw/3.state" &&
	box --frames 37 --stick -60 30 --state-in "$mw/3.state" --state-out "$mw/4.state" &&
	box --frames 120 --press 5:4 "P1 Gamepad A" --state-in "$mw/4.state" --save-out "$mw/mono.eep" || true
	tags="$(python3 -c "
import sys
d = open(sys.argv[1], 'rb').read()
print(d[0x34:0x36] == b'DA' and d[0x1FC:0x1FE] == b'HI' and d[0x1D1] == 1)" "$mw/mono.eep" 2> /dev/null)"
	if [ "$tags" = "True" ]; then
		say_pass "N64 local save data: Super Mario 64's EEPROM exports in the game's order, sound mode MONO"
	else
		say_fail "N64 local save data: Super Mario 64's EEPROM exports in the game's order, sound mode MONO" "no DA / HI tags where the game puts them, or not MONO"
	fi
	a="$("$native" --machine N64 --rom "$mw/rom" --save-in "$mw/mono.eep" --quiet --frames 900 --press 650:5 "P1 Gamepad Start" | tail -1)"
	cp "$mw/mono.eep" "$mw/mono-in.eep"
	printf '{"rom":["rom"],"savedata":["mono-in.eep"]}' > "$mw/slots"
	b="$("$runwbx" "$wbx" "$mw" --machine N64 --quiet --frames 900 --press 650:5 "P1 Gamepad Start" | tail -1)"
	c="$("$native" --machine N64 --rom "$mw/rom" --quiet --frames 900 --press 650:5 "P1 Gamepad Start" | tail -1)"
	if is_digest "$a" && [ "$a" = "$b" ] && [ "${a%%  audio*}" != "${c%%  audio*}" ]; then
		say_pass "N64 local save data: a run from the exported save reaches a file select that is not the fresh one (native == sandbox)"
		echo "     $a"
	else
		say_fail "N64 local save data: a run from the exported save reaches a file select that is not the fresh one (native == sandbox)" "from the save, native  $a
     from the save, sandbox $b
     without a save         $c"
	fi
else
	echo "SKIP N64 local save data (no Super Mario 64 in tests/local/N64)"
fi
compare "GB libbet"          GB  libbet.gb          --frames 200
compare "GB libbet, Start held" GB libbet.gb        --frames 200 --hold Start
# The Game Boy Color boot ROM is the one file a Color machine must have,
# and it runs a plain Game Boy cartridge in compatibility mode: libbet is
# that cartridge, so the leg boots the ROM under test and then the game.
compare "GBC libbet"          GBC libbet.gb          --frames 200
compare "GBC libbet, Start held" GBC libbet.gb        --frames 200 --hold Start
compare "GBA arm tests"      GBA gba-arm.gba        --frames 200
compare "GBA arm tests, A held" GBA gba-arm.gba     --frames 200 --hold A
# The PlayStation with nothing in its drive: the BIOS boots, draws its logo and
# settles into the shell. No content, and still a whole machine to compare.
compare "PS1 BIOS shell"     PS1 -                  --frames 400
# An MSX with nothing in its slot boots its own BASIC - a whole machine, and
# the only content this one has, since nobody has a freely redistributable MSX
# cartridge here.
compare "MSX BASIC"          MSX -                  --frames 400
# The MSX's own keyboard is part of the machine, not a numbered port: a gamepad
# in Controller Port 1 was refused as "no such device for that port", because
# port 1 WAS the keyboard (chimera#141). And a project written before that may
# still name the keyboard there, which must keep loading.
compare "MSX gamepad in port 1" MSX -             --frames 400 --port 1 gamepad
compare "MSX, port 1 naming the keyboard" MSX -   --frames 400 --port 1 japanese

echo
echo "== a memory tool is offered each memory once =="
memories "N64 helloworld-cpu" N64 helloworld-cpu.n64 RDRAM --frames 30
memories "GB libbet"          GB  libbet.gb          ""    --frames 30
memories "GBC libbet"         GBC libbet.gb          ""    --frames 30

echo
echo "== the machine survives being saved and reloaded =="
rerecord "N64 helloworld-cpu" N64 helloworld-cpu.n64 --frames 130
rerecord "N64 input, A held"  N64 input-cpu.n64      --frames 200 --hold "P1 Gamepad A"
rerecord "GB libbet"          GB  libbet.gb          --frames 200
rerecord "GBC libbet"         GBC libbet.gb          --frames 200
rerecord "GBA arm tests"      GBA gba-arm.gba        --frames 200
rerecord "PS1 BIOS shell"     PS1 -                  --frames 400
rerecord "MSX BASIC"          MSX -                  --frames 400

echo
echo "== a machine told the same thing twice does not notice =="
input_discipline "N64 helloworld-cpu" N64 helloworld-cpu.n64 --frames 130
input_discipline "N64 input, A held"  N64 input-cpu.n64      --frames 200 --hold "P1 Gamepad A"
input_discipline "GB libbet"          GB  libbet.gb          --frames 200
input_discipline "GBC libbet"         GBC libbet.gb          --frames 200
input_discipline "GBA arm tests"      GBA gba-arm.gba        --frames 200
input_discipline "PS1 BIOS shell"     PS1 -                  --frames 400
input_discipline "MSX BASIC"          MSX -                  --frames 400

# The Neo Geo Pocket is the machine this was written for: ares presses its power
# button itself when the BIOS halts, and it will not boot without a cartridge, so
# the leg can only run for somebody who owns one.
echo
echo "== the same, on content only this developer has =="
with_local discipline NGPC --frames 400
with_local rewind     NGPC 200 --frames 400
with_local rerecord   NGPC --frames 200
# The PC Engine and the SuperGrafx have no freely distributable software either.
with_local compare    PCE  --frames 300
with_local rerecord   PCE  --frames 200
with_local rewind     PCE  120 --frames 300
with_local compare    SGX  --frames 300
with_local rerecord   SGX  --frames 200
with_local rewind     SGX  120 --frames 300
# The Super Famicom, the 32X and the two MSXes: cartridges nobody may hand out.
# The MSX is here as well as in the BASIC leg above because a machine with a
# CARTRIDGE in it exercises a different path - it is the one that was broken.
# A Sufami Turbo: the base cartridge in tests/local/ST/, its minicarts in
# tests/local/ST-sub/ (one or two: a second goes into slot B).
with_local_as compare  ST  SFC --frames 400
with_local_as rerecord ST  SFC --frames 200
with_local_as rewind   ST  SFC 120 --frames 400
# A Nintendo 64DD with its drive EMPTY: the drive's IPL ROM (tests/firmware/
# n64ddIpl) starts, loads itself and waits for a disk. Booted from the drive by
# the core's own boot (patch 0027), so this needs no disk, only the IPL.
compare  "N64DD IPL, no disk"  N64DD - --frames 300
rerecord "N64DD IPL, no disk"  N64DD - --frames 200
# A Nintendo 64DD: its IPL ROM in tests/firmware/n64ddIpl, a disk in
# tests/local/N64DD/. It boots from the drive with its cartridge slot empty.
with_local compare    N64DD --frames 600
with_local rerecord   N64DD --frames 200

# A 64DD game saves on its disk, and Export Save Data hands the disk out once a
# game has written to it (patch 0028). The route is SimCity 64's to its first
# save: Start, Beginner mode, and A through Dr. Wright's welcome. A disk that
# does not write on that route says SKIP. Then the exported disk is the game:
# it must boot the same in both builds, and the same route on it must export
# the same disk again - a disk that came out in the wrong byte order, or lost
# what was written, does neither.
dd_route() {  # <work dir> <out disk> : the route, in the sandbox
	dw="$1"; out="$2"
	rm -f "$out"
	"$runwbx" "$wbx" "$dw" --machine N64DD --quiet --frames 3000 \
		--press 2400:6 "P1 Gamepad Start" --press 2700:6 "P1 Gamepad A" \
		--state-out "$work/dd-0.state" > /dev/null 2>&1 || return 1
	for i in 1 2 3 4; do
		set --
		k=0
		while [ $k -lt 16 ]; do
			set -- "$@" --press "$((k * 40 + 10)):5" "P1 Gamepad A"
			k=$((k + 1))
		done
		"$runwbx" "$wbx" "$dw" --machine N64DD --quiet --frames 640 "$@" \
			--state-in "$work/dd-$((i - 1)).state" --state-out "$work/dd-$i.state" \
			--save-out "$out" > /dev/null 2>&1 || return 1
	done
}

if [ -n "$(local_content N64DD)" ] && [ -f "$root/tests/firmware/n64ddIpl" ]; then
	rm -rf "$content/.local-N64DD-export"
	ln -s "$(local_content N64DD)" "$content/.local-N64DD-export"
	setup_work N64DD .local-N64DD-export
	rm -rf "$content/.local-N64DD-export"
	dd_route "$work/w" "$work/dd-export.ndd"
	if [ ! -s "$work/dd-export.ndd" ]; then
		echo "SKIP N64DD disk export (the local disk wrote nothing on SimCity 64's route)"
	else
		# the exported disk as the project's game, under the name a project gives it
		mkdir -p "$work/dd"
		rm -f "$work/dd"/*
		cp "$work/dd-export.ndd" "$work/dd/game.ndd"
		cp "$work/w/settings" "$work/w/n64ddIpl" "$work/dd/"
		printf '{"rom":["game.ndd"]}' > "$work/dd/slots"
		a="$("$native" --machine N64DD --quiet --firmware "$root/tests/firmware/n64ddIpl" --rom "$work/dd/game.ndd" --frames 600 | tail -1)"
		b="$("$runwbx" "$wbx" "$work/dd" --machine N64DD --quiet --frames 600 | tail -1)"
		# and it starts the way the disk it came from does: the same picture
		# at frame 600 (a disk in the wrong byte order stops in the IPL)
		o="$("$native" --machine N64DD --quiet --firmware "$root/tests/firmware/n64ddIpl" --rom "$work/w/rom" --frames 600 | tail -1)"
		if is_digest "$a" && [ "$a" = "$b" ] && [ "${a%%  audio*}" = "${o%%  audio*}" ]; then
			say_pass "N64DD disk export: the written disk boots like the original, native == sandbox"
			echo "     $a"
		else
			say_fail "N64DD disk export: the written disk boots like the original, native == sandbox" "native   $a
     sandbox  $b
     original $o"
		fi
		dd_route "$work/dd" "$work/dd-export2.ndd"
		if [ -s "$work/dd-export2.ndd" ] && cmp -s "$work/dd-export.ndd" "$work/dd-export2.ndd"; then
			say_pass "N64DD disk export: the same route on the exported disk exports the same disk"
		else
			say_fail "N64DD disk export: the same route on the exported disk exports the same disk" "the second export differs or is missing"
		fi
	fi
else
	echo "SKIP N64DD disk export (nothing in tests/local/N64DD, or no tests/firmware/n64ddIpl)"
fi
with_local_as compare  BSX SFC --frames 400
with_local_as rerecord BSX SFC --frames 200
with_local_as rewind   BSX SFC 120 --frames 400
with_local compare    SFC  --frames 300
with_local rerecord   SFC  --frames 200
with_local rewind     SFC  120 --frames 300
with_local compare    32X  --frames 300
with_local rerecord   32X  --frames 200
with_local rewind     32X  120 --frames 300
with_local compare    MSX  --frames 300
with_local rerecord   MSX  --frames 200
with_local compare    MSX2 --frames 300
with_local rerecord   MSX2 --frames 200
with_local rewind     MSX2 120 --frames 300
with_local compare    MCD  --frames 400
with_local rerecord   MCD  --frames 200
with_local rewind     MCD  120 --frames 400
with_local compare    PCECD --frames 400
with_local rerecord   PCECD --frames 200
with_local rewind     PCECD 120 --frames 400
with_local compare    MCD32X --frames 400
with_local rerecord   MCD32X --frames 200
with_local rewind     MCD32X 120 --frames 400

echo
echo "== the Mega CD BIOS: any file, its known dumps named =="
# chimera#725 (user-decided in Chimera, 2026-12-04): each region's entry takes
# any file of a BIOS's size ("acceptAny") and names the known good dumps, the
# one it pins by its label and the others in "sha1s". The pinned hashes stay
# what they were, so a project made before still finds its file; and no dump
# known to be bad is named, nor a BIOS ares does not run as a Mega CD: the
# X'Eye's and the Wondermega M2's (they never see the disc) and a LaserActive's.
# Read off the committed waterbox.config, so it runs anywhere.
if out="$(python3 - "$here/waterbox.config" <<'PY'
import json, re, sys
cfg = json.load(open(sys.argv[1]))
pinned = {"usa": "5A8C4B91D3034C1448AAC4B5DC9A6484FCE51636", "japan": "230EBFC49DC9E15422089474BCC9FA040F2C57EB",
          "europe": "7063192AE9F6B696C5B81BC8F0A9FE6F0C400E58"}
left_out = ["BD3EE0C8", "2F397218", "27358448", "0CCB6A35", "830B4141", "523B3125", "0CBA6B33", "CFCF092E", "45134EF8",
            "73FC9C01", "DC68146A", "762D20EB", "2BD871E5", "651F14D5", "B3F32E40", "AA811861", "8AF16222", "B3B1D880",
            "26237B33"]
wrong, named = [], 0
regions = {}
for e in cfg["firmware"]:
    if e["id"] != "megaCdBios":
        continue
    region = next((c["is"] for c in (e.get("requiredWhen") or {}).get("all", []) if c.get("setting") == "mcd.bios"), "?")
    regions[region] = e
    if e.get("acceptAny") is not True:
        wrong.append(region + ": does not take any file (acceptAny)")
    if e.get("size") != 131072:
        wrong.append(region + ": its size is not 131072")
    if e.get("sha1") != pinned.get(region):
        wrong.append(region + ": pins " + str(e.get("sha1")) + ", not " + str(pinned.get(region)))
    if not e.get("label"):
        wrong.append(region + ": the dump it pins has no name (label)")
    for item in e.get("sha1s", []):
        if not isinstance(item, dict) or not re.fullmatch(r"[0-9A-F]{40}", item.get("sha1", "")) or not item.get("label"):
            wrong.append(region + ": " + json.dumps(item) + " is not a named dump")
        else:
            named += 1
    for h in [e.get("sha1", "")] + [i.get("sha1", "") if isinstance(i, dict) else i for i in e.get("sha1s", [])]:
        if h[:8] in left_out:
            wrong.append(region + ": names " + h + ", which is left out")
if sorted(regions) != ["europe", "japan", "usa"]:
    wrong.append("the regions are " + ", ".join(sorted(regions)))
print("\n     ".join(wrong) if wrong else "3 regions, each pinning what it did, %d more dumps named" % named)
sys.exit(1 if wrong else 0)
PY
)"; then
	say_pass "every region's Mega CD BIOS takes any file and names its known dumps"
	echo "     $out"
else
	say_fail "every region's Mega CD BIOS takes any file and names its known dumps" "$out"
fi

echo
echo "== a Japanese Mega CD BIOS gets a Japanese console =="
# chimera#725. A Japanese Mega CD BIOS from v1.00O on reads the console's region
# and, on an export console, stops at a cyan screen that says "ERROR! THIS IS AN
# NTSC-COMPATIBLE MEGA-CD FOR EXCLUSIVE USE IN JAPAN AND SOUTHEAST ASIA". With
# mcd.bios=japan the machine is Japanese and the BIOS shows its title screen.
# The leg reads which off frame 900, by how many colours it has, for the same
# BIOS on both consoles, so the export run is its own control; and the
# Japanese machine must be the same in both flavours. Needs the Japanese BIOS
# and a disc: the BIOS starts only with one in the tray.
jpfw="$root/tests/firmware/megaCdBios.japan"
jpdisc="$(local_content MCD)"
if [ -f "$jpfw" ] && [ -n "$jpdisc" ] && [ -d "$jpdisc" ] && [ -n "$(medium_in_dir "$jpdisc")" ]; then
	cue="$jpdisc/$(medium_in_dir "$jpdisc")"
	colours() {
		python3 -c 'import sys
d = open(sys.argv[1], "rb").read()
p = d.split(b"\n", 3)[3]
print(len({p[i:i + 3] for i in range(0, len(p), 3)}))' "$1" 2>/dev/null || echo 0
	}
	rm -f "$work/jp.ppm" "$work/export.ppm"
	"$native" --machine MCD --set mcd.bios=japan --firmware "$jpfw" --rom "$cue" --quiet \
		--frames 901 --dump-frame 900 --dump-to "$work/jp.ppm" >/dev/null 2>&1
	"$native" --machine MCD --firmware "$jpfw" --rom "$cue" --quiet \
		--frames 901 --dump-frame 900 --dump-to "$work/export.ppm" >/dev/null 2>&1
	jp="$(colours "$work/jp.ppm")"
	ex="$(colours "$work/export.ppm")"
	if [ "$jp" -gt 16 ] && [ "$ex" -le 8 ]; then
		say_pass "a Japanese Mega CD BIOS shows its title on a Japanese console and stops on an export one"
		echo "     frame 900: $jp colours on the Japanese console, $ex on the export one"
	else
		say_fail "a Japanese Mega CD BIOS shows its title on a Japanese console and stops on an export one" \
			"frame 900: $jp colours on the Japanese console (more than 16 wanted), $ex on the export one (8 or fewer wanted)"
	fi
	rm -rf "$work/w"; mkdir -p "$work/w"
	for f in "$jpdisc"/*; do
		[ -f "$f" ] && ln -s "$(cd "$(dirname "$f")" && pwd)/$(basename "$f")" "$work/w/$(basename "$f")"
	done
	printf '{"rom":["%s"]}' "$(medium_in_dir "$jpdisc")" > "$work/w/slots"
	printf '{"machine":"mcd","mcd.bios":"japan"}' > "$work/w/settings"
	cp "$jpfw" "$work/w/megaCdBios"
	a="$("$native" --machine MCD --set mcd.bios=japan --firmware "$jpfw" --rom "$cue" --quiet --frames 600 | tail -1)"
	b="$("$runwbx" "$wbx" "$work/w" --machine MCD --rom "$work/w/$(medium_in_dir "$jpdisc")" --quiet --frames 600 | tail -1)"
	if is_digest "$a" && [ "$a" = "$b" ]; then
		say_pass "the Japanese Mega CD (native == sandbox)"
		echo "     $a"
	else
		say_fail "the Japanese Mega CD (native == sandbox)" "native  $a
     sandbox $b"
	fi
else
	echo "SKIP the Japanese Mega CD (needs tests/firmware/megaCdBios.japan and a disc in tests/local/MCD)"
fi

echo
echo "== a machine put back to a frame it has left =="
rewind "N64 helloworld-cpu" N64 helloworld-cpu.n64 60  --frames 130
rewind "N64 input, A held"  N64 input-cpu.n64      120 --frames 200 --hold "P1 Gamepad A"
# the recompiler's generated code is guest memory, so it goes back with the rest
extra_settings=',"n64Cpu":"interpreter"'
rewind "N64 input, A held, interpreter" N64 input-cpu.n64 120 --frames 200 --hold "P1 Gamepad A"
extra_settings=""
rewind "GB libbet"          GB  libbet.gb          120 --frames 200
rewind "GBA arm tests"      GBA gba-arm.gba        120 --frames 200
rewind "PS1 BIOS shell"     PS1 -                  200 --frames 400
rewind "MSX BASIC"          MSX -                  200 --frames 400

echo
echo "== the same run twice is the same machine =="
deterministic "N64" N64 helloworld-cpu.n64 --frames 60
deterministic "GB"  GB  libbet.gb          --frames 120
deterministic "GBA" GBA gba-arm.gba        --frames 120
deterministic "PS1" PS1 -                  --frames 300
deterministic "MSX" MSX -                  --frames 300

echo
echo "== the refresh rate is the machine's own =="
# A core that says 60Hz for a machine that runs at 59.7275 makes a recording
# whose sound drifts a second clear of its picture over half an hour, and a
# movie whose length in seconds is wrong by the same amount. Nothing else in
# the gate can see that: every digest is per frame, and a frame is a frame
# whatever rate it is played at.
#
# Two machines here cannot say in time - the Atari 2600 and the WonderSwan
# count the lines their program drew - and DECLARE their rate in machines.h
# instead. This leg is what stops a declared number being wrong: it asks the
# machine what it thinks once it has been running, and the declaration has to
# agree exactly. It can only ask the machines the gate has content for, so the
# declared two are checked by hand against a commercial cartridge; PLAN.md says
# so and says what the numbers were.
refresh_is() {
	leg="$1"; id="$2"; rom="$3"; want="$4"; shift 4
	if [ "$rom" = "-" ]; then set -- "$@"; else set -- --rom "$(native_rom "$rom")" "$@"; fi
	fw="$(firmware_for "$id")"
	if [ -n "$fw" ]; then
		# the gate skips a machine whose BIOS the developer has not put there,
		# the same way every other leg does
		if [ ! -f "$fw" ]; then echo "SKIP $leg refresh rate (no console BIOS in tests/firmware)"; return; fi
		set -- "$@" --firmware "$fw"
	fi
	line="$("$native" --machine "$id" --quiet --report-refresh "$@" 2>/dev/null | grep '^refresh ')"
	declared="$(echo "$line" | awk '{print $3}')"
	observed="$(echo "$line" | awk '{print $5}')"
	if [ -z "$observed" ]; then
		say_fail "$leg refresh rate" "the core reported nothing"
	elif [ "$observed" != "$want" ]; then
		say_fail "$leg refresh rate" "wanted $want, got $observed"
	elif [ "$declared" != "0/0" ] && [ "$declared" != "$observed" ]; then
		say_fail "$leg refresh rate" "machines.h declares $declared, the machine says $observed"
	else
		if [ "$observed" = "60/1" ] || [ "$observed" = "50/1" ]; then
			say_pass "$leg refresh is $observed, the nominal rate ares hints there"
		else
			say_pass "$leg refresh is $observed, the machine's own and not a flat 60"
		fi
	fi
}
# What each machine's own clock divides out to, and none of them is 60.
refresh_is "GB"  GB  libbet.gb    262144/4389 --frames 120
refresh_is "GBA" GBA gba-arm.gba  262144/4389 --frames 120
# The Nintendo 64 is the exception, and deliberately: ares hints a flat 60 with
# a TODO beside it, and 60 is what mupen and BizHawk record N64 movies at.
refresh_is "N64" N64 helloworld-cpu.n64 60/1 --frames 120
refresh_is "PS1" PS1 -            60/1 --frames 300
refresh_is "MSX" MSX -            183843/3068 --frames 300

echo
echo "== input reaches the machine =="
# A leg that only proved two builds agree would pass just as well with the input
# wire cut. These prove the machine NOTICED - each distinct input has to produce
# a distinct machine.
idle="$("$native" --machine N64 --rom "$content/input-cpu.n64" --quiet --frames 200 | tail -1)"
held="$("$native" --machine N64 --rom "$content/input-cpu.n64" --quiet --frames 200 --hold "P1 Gamepad A" | tail -1)"
other="$("$native" --machine N64 --rom "$content/input-cpu.n64" --quiet --frames 200 --hold "P1 Gamepad Start" | tail -1)"
stick="$("$native" --machine N64 --rom "$content/input-cpu.n64" --quiet --frames 200 --stick 127 0 | tail -1)"
stick2="$("$native" --machine N64 --rom "$content/input-cpu.n64" --quiet --frames 200 --stick 40 0 | tail -1)"
if [ "$idle" != "$held" ] && [ "$held" != "$other" ]; then
	say_pass "N64 buttons (idle, A and Start each make a different machine)"
else
	say_fail "N64 buttons" "idle  $idle
     A     $held
     Start $other"
fi
if [ "$idle" != "$stick" ] && [ "$stick" != "$stick2" ]; then
	say_pass "N64 analogue stick (centre, full and half deflection all differ)"
else
	say_fail "N64 analogue stick" "centre $idle
     full   $stick
     half   $stick2"
fi

gbfw="$(firmware_for GB)"
if [ ! -f "$gbfw" ]; then
	echo "SKIP GB buttons (no console BIOS in tests/firmware)"
	gbidle=skip; gba=skip; gbstart=skip
else
gbidle="$("$native" --machine GB --firmware "$gbfw" --rom "$content/libbet.gb" --quiet --frames 200 | tail -1)"
gba="$("$native" --machine GB --firmware "$gbfw" --rom "$content/libbet.gb" --quiet --frames 200 --hold A | tail -1)"
gbstart="$("$native" --machine GB --firmware "$gbfw" --rom "$content/libbet.gb" --quiet --frames 200 --hold Start | tail -1)"
if ! is_digest "$gbidle"; then
	say_fail "GB buttons" "a run produced no digest: $gbidle"
elif [ "$gbidle" != "$gba" ] && [ "$gba" != "$gbstart" ]; then
	say_pass "GB buttons (idle, A and Start each make a different machine)"
else
	say_fail "GB buttons" "idle  $gbidle
     A     $gba
     Start $gbstart"
fi
fi

echo
echo "== the stick is the byte the movie recorded =="
# A Nintendo 64 movie is written in the signed byte the controller reports,
# which is what mupen and BizHawk record. ares shapes a modern thumbstick
# through a deadzone and an octagonal gate on the way in; patches/ares/0008
# takes that out, and this leg is what says so. The small values matter most:
# before the patch everything under about eight vanished into the deadzone.
stick_exact=1
for pair in "0 0" "1 0" "-1 0" "5 0" "85 -70" "127 127" "-128 -128"; do
	# shellcheck disable=SC2086
	got="$("$native" --machine N64 --rom "$content/input-cpu.n64" --quiet --frames 220 --stick $pair --report-stick | tail -1)"
	want="stick reported x=$(echo "$pair" | cut -d' ' -f1) y=$(echo "$pair" | cut -d' ' -f2)"
	if [ "$got" != "$want" ]; then
		stick_exact=0
		echo "     typed $pair -> $got"
	fi
done
if [ "$stick_exact" -eq 1 ]; then
	say_pass "every stick byte reaches the machine unchanged"
else
	say_fail "every stick byte reaches the machine unchanged" "see above"
fi

echo
echo "== the boot the cartridge is handed =="
# This core has no PIF boot ROM - it is Nintendo's and does not travel here - so
# a Nintendo 64 is booted by PIF::bootHLE, which puts the machine into the state
# the cartridge's own boot code is entitled to find. That claim is only worth
# anything against the real thing, so: boot the same cartridge both ways and
# require the difference to be EXACTLY what an HLE boot cannot reproduce.
#
# Naming the differences rather than counting them is the point. A new one
# appearing is this leg's whole reason to exist, and a table of "known
# differences" that nobody reads would hide it.
pif_rom="$root/tests/firmware/pifNtsc"
if [ ! -f "$pif_rom" ]; then
	echo "SKIP the HLE boot against a real one (no PIF ROM in tests/firmware)"
else
	"$native" --machine N64 --rom "$content/helloworld-cpu.n64" --quiet --frames 200 \
		--boot-probe >"$work/boot-hle.txt" 2>&1
	"$native" --machine N64 --rom "$content/helloworld-cpu.n64" --quiet --frames 200 \
		--boot-probe --pif-rom "$pif_rom" >"$work/boot-real.txt" 2>&1
	grep '^BOOTPROBE' "$work/boot-hle.txt"  | sort > "$work/hle.sorted"
	grep '^BOOTPROBE' "$work/boot-real.txt" | sort > "$work/real.sorted"
	if [ ! -s "$work/hle.sorted" ] || [ ! -s "$work/real.sorted" ]; then
		say_fail "the HLE boot against a real one" "one of the two runs never reached the cartridge"
	else
		# what the machine hands over that an HLE boot cannot have: the cycle
		# counter and the two free-running clocks, the boot ROM's scratch space
		# in RSP instruction memory (all but its first eight words, imem0 to
		# imem7, which bootHLE writes and which must match), the registers its
		# checksum loop left behind, and a serial transfer caught halfway.
		expected="r1 r2 r3 r12 r13 r14 r15 r25 lo hi c9 imem"
		unexpected=""
		for field in $(diff "$work/real.sorted" "$work/hle.sorted" \
			| sed -n 's/^[<>] BOOTPROBE \([^ ]*\) .*/\1/p' | sort -u); do
			case " $expected " in *" $field "*) continue ;; esac
			case "$field" in io) continue ;; esac
			unexpected="$unexpected $field"
		done
		# the two hardware clocks and the mid-transfer serial interface, by address
		for line in $(diff "$work/real.sorted" "$work/hle.sorted" \
			| sed -n 's/^[<>] BOOTPROBE io \([a-z]*\) \([0-9a-f]*\) .*/\1:\2/p' | sort -u); do
			case "$line" in dp:04100010|si:04800018) continue ;; esac
			unexpected="$unexpected $line"
		done
		if [ -z "$unexpected" ]; then
			say_pass "the HLE boot hands over what a real boot hands over"
			echo "     everything but the cycle counter, the boot ROM's scratch and two free-running clocks"
		else
			say_fail "the HLE boot hands over what a real boot hands over" \
				"also differs in:$unexpected"
		fi
	fi
fi

echo
echo "== the picture is the one the hardware draws =="
# PeterLemon's repository ships the picture each program produces on a real
# console. The CPU one is a plain framebuffer, so with the video interface's
# filtering off it should match exactly - and it does, to the pixel. See
# docs/PLAN.md for why the RDP one is not held to the same test yet.
"$native" --machine N64 --rom "$content/helloworld-cpu.n64" --quiet --frames 130 --fast-vi \
	--dump-frame 120 --dump-to "$work/frame.ppm" >/dev/null 2>&1
if out="$(python3 "$here/tests/compare-picture.py" "$content/helloworld-cpu.png" "$work/frame.ppm" 0 2>&1)"; then
	say_pass "N64 helloworld-cpu is pixel-exact against real hardware"
	echo "     $out"
else
	say_fail "N64 helloworld-cpu is pixel-exact against real hardware" "$out"
fi

echo
echo "== the CPU is right, according to somebody else's tests =="
# jsmolka's ARM suite prints its verdict on screen. Reading a picture is a
# roundabout way to run a test suite, and it is the only way a test ROM has to
# talk - so the leg looks for the words rather than for a digest, which also
# means it cannot pass by agreeing with itself.
fw="$root/tests/firmware/gbaBios"
if [ -f "$fw" ]; then
	"$native" --machine GBA --firmware "$fw" --rom "$content/gba-arm.gba" --quiet \
		--frames 300 --dump-frame 280 --dump-to "$work/gba.ppm" >/dev/null 2>&1
	if out="$(python3 "$here/tests/read-verdict.py" "$work/gba.ppm" 2>&1)"; then
		say_pass "GBA passes jsmolka's ARM test suite"
		echo "     it says: $out"
	else
		say_fail "GBA passes jsmolka's ARM test suite" "$out"
	fi
else
	echo "SKIP GBA arm test suite (no console BIOS in tests/firmware)"
fi

echo
echo "== the tape plays, because something can press play =="
# ares' tape is a peripheral with a transport, not a node of inputs:
# Tape::allocate says setSupportPlay(true) and the machine samples nothing
# while it is stopped - "if(!node || !node->playing()) return 0". This core
# took .tap and .tzx and declared no way to press it, so LOAD "" waited for a
# signal that never came (chimera#134).
#
# The leg types LOAD "" and then runs the SAME machine twice, once pressing
# Tape Play and once not. Requiring the two to differ is the negative control
# built in: if the transport does nothing, the two runs agree and the leg
# fails, which is exactly what it did before the fix. Comparing against a
# stored digest would not have that property - it would pass the day somebody
# broke the keyboard instead.
zxsfw="$(firmware_for ZXS)"
zxstape="$(local_content ZXS)"
if [ -n "$zxsfw" ] && [ -f "$zxsfw" ] && [ -n "$zxstape" ]; then
	# LOAD is J; each quote is SYMBOL SHIFT held over P; then ENTER.
	set -- --press 120:6 "Keyboard J" \
	       --press 140:8 "Keyboard SYMBOL SHIFT" --press 142:4 "Keyboard P" \
	       --press 160:8 "Keyboard SYMBOL SHIFT" --press 162:4 "Keyboard P" \
	       --press 190:6 "Keyboard ENTER"
	quiet_tape="$("$native" --machine ZXS --firmware "$zxsfw" --rom "$zxstape" \
		--frames 1800 --digest-every 1800 "$@" 2>/dev/null | grep '^frame' | tail -1)"
	played_tape="$("$native" --machine ZXS --firmware "$zxsfw" --rom "$zxstape" \
		--frames 1800 --digest-every 1800 "$@" --press 220:4 "Tape Play" 2>/dev/null \
		| grep '^frame' | tail -1)"
	if [ -z "$quiet_tape" ] || [ -z "$played_tape" ]; then
		say_fail "the ZX Spectrum loads a tape when play is pressed" "one of the runs printed no digest"
	elif [ "$quiet_tape" = "$played_tape" ]; then
		say_fail "the ZX Spectrum loads a tape when play is pressed" \
			"pressing Tape Play changed nothing: $played_tape"
	else
		say_pass "the ZX Spectrum loads a tape when play is pressed"
		echo "     stopped: $(echo "$quiet_tape" | sed 's/.*video /video /;s/ audio.*//')"
		echo "     playing: $(echo "$played_tape" | sed 's/.*video /video /;s/ audio.*//')"
	fi
	# And the runner leaves as it should. The two runs above print their digest
	# and then used to die in static destruction - a tape node outliving the
	# Tape object its unload callback captures - with a segfault nothing here
	# looked at, because only the digest was read (machine::shutdown).
	"$native" --machine ZXS --firmware "$zxsfw" --rom "$zxstape" --frames 60 --digest-every 60 >/dev/null 2>&1
	rc=$?
	if [ "$rc" -eq 0 ]; then
		say_pass "the ZX Spectrum runner exits cleanly after a tape run"
	else
		say_fail "the ZX Spectrum runner exits cleanly after a tape run" "exit status $rc"
	fi
else
	echo "SKIP ZX Spectrum tape (needs tests/firmware/zxsBios and a .tzx in tests/local/ZXS)"
fi

echo
echo "== every key of the ZX Spectrum is the key it is named for =="
# ares lists the Spectrum's keys in one array and a comma inside a string
# literal - "C," "V" - made one key called "C,V" of two, so the list came up
# one short and every key after it answered to its neighbour's name
# (chimera#232, patch 0026). The digest legs cannot see that: a machine with
# its keys shuffled is deterministic too.
#
# So the leg asks the Spectrum's own ROM what was pressed. The 48K ROM's
# keyboard routine leaves the code of the last key in LAST_K, 0x5C08, and at
# the prompt the machine is in K mode, where K-DECODE turns a letter into its
# keyword by adding 0xA5 to the capital's ASCII - A is NEW, 0xE6, and Z is
# COPY, 0xFF. A digit is its own ASCII, ENTER is 0x0D and SPACE is 0x20.
# That is the ROM's arithmetic; nothing in it comes from this core.
#
# Each key is pressed alone on a fresh machine, in both flavours. The medium
# is a tape of one header the gate writes itself: the machine wants one and
# the ROM never reads it unless told to LOAD, so the leg needs the BIOS and
# nothing a developer has to own.
if [ -n "$zxsfw" ] && [ -f "$zxsfw" ]; then
	rm -rf "$work/w"; mkdir -p "$work/w"
	printf '\023\000\000\000GATE      \000\000\000\200\000\000\227' > "$work/w/blank.tap"
	printf '{"rom":["blank.tap"]}' > "$work/w/slots"
	printf '{"machine":"zxs"}' > "$work/w/settings"
	cp "$zxsfw" "$work/w/$(basename "$zxsfw")"
	last_k() { od -An -tx1 -j $((0x5C08 - 0x4000)) -N1 "$1" 2>/dev/null | tr -d ' \n'; }
	keys=0
	wrong=""
	for key in 1 2 3 4 5 6 7 8 9 0 Q W E R T Y U I O P A S D F G H J K L ENTER \
	           Z X C V B N M "SPACE BREAK"; do
		case "$key" in
			ENTER) code="0d" ;;
			"SPACE BREAK") code="20" ;;
			[0-9]) code="$(printf '%02x' "'$key")" ;;
			*) code="$(printf '%02x' $(($(printf '%d' "'$key") + 0xA5)))" ;;
		esac
		keys=$((keys + 1))
		rm -f "$work/k-native.0" "$work/k-sandbox.0"
		"$native" --machine ZXS --firmware "$zxsfw" --rom "$work/w/blank.tap" --quiet \
			--frames 220 --press 150:6 "Keyboard $key" --dump-bus "$work/k-native" >/dev/null 2>&1
		"$runwbx" "$wbx" "$work/w" --machine ZXS --quiet \
			--frames 220 --press 150:6 "Keyboard $key" --dump-bus "$work/k-sandbox" >/dev/null 2>&1
		a="$(last_k "$work/k-native.0")"
		b="$(last_k "$work/k-sandbox.0")"
		if [ "$a" != "$code" ] || [ "$b" != "$code" ]; then
			wrong="$wrong
     $key: the ROM gives $code, native read '${a}', sandbox read '${b}'"
		fi
	done
	if [ -z "$wrong" ]; then
		say_pass "the ZX Spectrum's $keys keys each reach the ROM as themselves (native and sandbox)"
	else
		say_fail "the ZX Spectrum's keys each reach the ROM as themselves" "$wrong"
	fi
else
	echo "SKIP ZX Spectrum keys (needs tests/firmware/zxsBios)"
fi

echo
echo "== Mega Drive overscan video width is not cropped to 1280 (chimera#855) =="
# ares' Mega Drive VDP outputs 1415-pixel overscan frames (and up to 588 lines
# in PAL interlaced mode, 486 in NTSC interlaced). Before raising VideoWidthMax
# and VideoHeightMax to 1415x588, the adapter clamped width to 1280 and cropped
# 135 pixels off the right edge of every Mega Drive and Mega CD frame.
rm -rf "$work/md-prog" "$work/md-int"
mkdir -p "$work/md-prog" "$work/md-int"
python3 - "$work/md-prog/test.md" "$work/md-int/test.md" <<'PYMD'
import struct, sys
def make_rom(interlace):
    rom = bytearray(0x4000)
    struct.pack_into(">II", rom, 0, 0x00FFFE00, 0x00000200)
    for off in range(8, 0x100, 4):
        struct.pack_into(">I", rom, off, 0x00000200)
    rom[0x100:0x110] = b"SEGA MEGA DRIVE "
    rom[0x1F0:0x1F3] = b"JUE"
    code = bytearray()
    code += struct.pack(">HI", 0x207C, 0x00C00004)
    code += struct.pack(">HH", 0x30BC, 0x8144)
    code += struct.pack(">HH", 0x30BC, 0x8C83 if interlace else 0x8C81)
    code += struct.pack(">H", 0x60FE)
    rom[0x200:0x200 + len(code)] = code
    return rom
open(sys.argv[1], "wb").write(make_rom(False))
open(sys.argv[2], "wb").write(make_rom(True))
PYMD
for mode in prog:1415x243 int:1415x486; do
	tag="${mode%%:*}"
	want="${mode#*:}"
	w="$work/md-$tag"
	printf '{"rom":["test.md"]}' > "$w/slots"
	printf '{"machine":"gen"}' > "$w/settings"
	nat_out="$("$native" --machine GEN --rom "$w/test.md" --frames 10 --quiet 2>/dev/null || true)"
	wbx_out="$("$runwbx" "$wbx" "$w" --machine GEN --frames 10 --quiet 2>/dev/null || true)"
	nat_dim="$(echo "$nat_out" | grep -oE '[0-9]+x[0-9]+' | tail -1)"
	wbx_dim="$(echo "$wbx_out" | grep -oE '[0-9]+x[0-9]+' | tail -1)"
	if [ "$nat_dim" != "$want" ] || [ "$wbx_dim" != "$want" ] || [ "$nat_out" != "$wbx_out" ]; then
		say_fail "GEN $tag outputs uncropped $want (native and sandbox match)" \
			"native='$nat_out' sandbox='$wbx_out'"
	else
		say_pass "GEN $tag outputs uncropped $want (native and sandbox match)"
	fi
done

echo
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
