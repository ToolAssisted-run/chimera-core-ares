# ares as a Chimera core

Why this port is shaped the way it is, what is done, and what is not.

The companion reading is Chimera's `docs/porting-a-core.md` (the order the work
goes in) and `docs/design-principles.md` (why Chimera wants what it wants).

## What ares is, and why it is worth the trouble

ares is one codebase emulating about thirty machines. Chimera's other fourteen
cores are each one emulator for one family; ares is the first where the
machinery, once in, is shared. The entry point was the **Nintendo 64**, which
Chimera has never had - and the reason to start there is that N64 is the
*hardest* of ares' systems to sandbox, so a port that works for it works for
the rest.

**Twenty-nine machines are declared now.** Thirteen need nothing of the user but
a cartridge: Nintendo 64, Famicom/NES, Game Boy, Game Boy Color, Mega Drive,
Master System, Game Gear, SG-1000, Atari 2600, WonderSwan, WonderSwan Color, ZX
Spectrum and MyVision. Eight want a console BIOS the user supplies: the Game Boy
Advance, ColecoVision, MSX, MSX2, Super Famicom, Atari 5200, Neo Geo AES and the
two Neo Geo Pockets. The 32X wants three BIOS files. And five load a disc: the
PlayStation, the Mega CD, the Mega CD 32X, the PC Engine CD - whose BIOS is
itself a cartridge - and the PC Engine and SuperGrafx beside them.

Four are validated by the gate on content anybody may have, and ten more by the
same three legs on commercial content only this developer has; fifteen have run
a real game here off the record. The rest are declared, built and enumerated but
have never run a game. See "What is proven and what is only declared" below,
because the difference matters.

## The three things that had to be solved

### 1. The renderer (user-decided, 2026-11-02, chimera#446)

The Nintendo 64's display processor (the RDP) is ares' own **paraLLEl-RDP**, a
Vulkan compute implementation, on the frontend's Vulkan device through
miniBox's Vulkan bridge. A Nintendo 64 project needs a graphics card with
Vulkan 1.1; on a computer with none (a CI runner), lavapipe does it.

Until 2026-11-02 the core drew the Nintendo 64 with angrylion's software
rasteriser, taken from the branch TASEmulators (BizHawk's organisation) keeps
for BizHawk's own ares port. Two things ended that: the owner's rule that
nothing comes from BizHawk, and Killer Instinct Gold (chimera#446), which
stayed black because that rasteriser received nonsense command lists and
stopped for good. The owner chose paraLLEl-RDP over angrylion's own upstream.
Measured first, natively on lavapipe: Killer Instinct Gold shows its logo, its
title and its first fighter at frames 600, 1200 and 2400. angrylion is gone,
and with it the MAME licence that made the built core non-commercial.

**A movie must replay the same on any card**, and a GPU renderer threatens that
in three ways. Each is closed:

- **When the RDP's writes reach RDRAM.** paraLLEl-RDP normally works on its
  own threads and shares RDRAM with the device, so what the CPU finds in RDRAM
  would depend on how far the GPU had got. Here it processes commands on the
  machine's thread (`ares/0035`, `ares/0038`), it never shares memory with the
  device but copies RDRAM in and out at points it chooses (`ares/0035`; the
  bridge cannot share memory anyway), and the machine waits for it at the end
  of every frame (`machine.cpp`). Its one timer only matters while work is
  still pending, which in this mode it never is.
- **What it keeps on the device.** TMEM, the hidden ninth bits of RDRAM the RDP
  writes, the count that seeds its dither noise, and the video interface's
  last picture and frame counts (a field is woven with the one before it, and
  the counts seed the VI's dither) live on the device, outside the machine.
  They are read back before every savestate (`StateSaving`, `ares/0032`,
  `ares/0036`, `ares/0037`, `ares/0041`, `ares/0042`), and every state command (the
  combiner, the tiles, the images, the colours) and every VI register is kept
  as last sent. After a load - which in the sandbox is a new Vulkan context -
  the renderer is made again and given all of it before it draws (`ares/0032`).
  ares' own states carry the same (`ares/0034`). The ninth bits the CPU reads
  and writes stay the machine's own (`ares/0006`), as they were with angrylion.
- **The card itself.** paraLLEl-RDP is written to be bit-exact against the
  hardware's behaviour, in integer arithmetic, on any Vulkan 1.1 card; the
  core asks the bridge only for what it carries (no push-descriptor templates,
  no buffer addresses: `ares/0039`) and accepts memory that is not coherent,
  which is all the bridge offers (`ares/0040`). One place where it was not
  exact read a value it never set, which a card is free to fill with anything
  (`ares/0044`, below).

**What was measured** (Killer Instinct Gold (U) (V1.2), lavapipe): the native
reference and the sandbox give the same machine, sound and picture at frame
1200; with a save and a load before every frame, natively and in the sandbox
for 1200 frames each, every frame's digests (picture, sound, memory, state)
equal the straight run's, and no bridge call was refused. A first try without
the noise count differed from frame 145, in the dither of a few thousand bytes
of the frame buffer; one without the video interface's last picture gave the
64DD's interlaced IPL screen another picture (only) after every load.

**On a real card.** The same Killer Instinct Gold project through Chimera's
runner (`chimera-run --gpu`), 1801 frames, on lavapipe under Linux and on a
GeForce GTX 1060 under Windows: the pictures at frames 600, 1200 and 1800, all
of RDRAM at the end and the recorded input log are identical between the two;
and on the 1060 a run keeping a state every frame (the greenzone) gives the
same as one keeping none. Speed on the 1060, first 600 frames: about 100
frames a second with no states, 42 with a state every frame - most of that
difference is the greenzone storing the 5 to 6 MB read back from the card for
every state (TMEM, the RDP's ninth bits, the last picture). The RDP's device is
made when the machine is built, so a card it cannot use is refused when the
project opens (`error.n64_needs_vulkan`), and what it keeps on the card is in
the card's own memory, copied out through a cached buffer only for a state.

Not looked into further: with the CPU recompiler, a run that takes one of
ares' own states every frame (the test runners' `--digest-every 1`, which
Chimera never does; its states are the sandbox's) parts between the native
reference and the sandbox in memory after some hundreds of frames, picture and
sound still equal. ares resets both recompilers whenever it takes a state, so
such a run recompiles everything every frame; with the interpreter the two
agree, and so do the test programs. It has nothing to do with the renderer.

**What it costs.** A Nintendo 64 project drawn this way needs a graphics card
with Vulkan 1.1 (Software, below, needs none). And a movie made on the core before 2026-11-02 (angrylion) is a movie of
another machine: what the RDP wrote, and when it reached RDRAM, were
angrylion's, so such a movie may not play back the same here. The project
pins the package it was made with, so Chimera says when the core differs.

**The picture.** A progressive picture comes out of paraLLEl-RDP at 240 lines
(288 for PAL); each is shown twice, so the picture is 640x480 (576) as it was.
Fast VI maps to its "Disable Video Interface Processing" and Bob Deinterlacing
to weave turned off. The first picture after a load can differ from the
straight run's in an interlaced game, where a field is woven with the one
before and the renderer made again has none; the machine does not.

#### Software, beside it (user-decided, 2026-11-03, chimera#481)

A user found the Software renderer faster on their computer: Pokemon Snap ran
at 40 to 50 frames a second with it and 35 to 40 with Vulkan. The owner chose
to offer it again, from **angrylion's own upstream** (angrylion RDP Plus,
`ata4/angrylion-rdp-plus` at 9c8b9ed, the submodule
`extern/angrylion-rdp-plus`) and not from TASEmulators' copy, and accepted
what that costs: the MAME licence, so the built core may be redistributed but
not sold or used commercially again. The Renderer setting offers `software`
beside `vulkan-hw`; `vulkan-hw` stays the default, so no project changes.

How it is put in:

- `ares/0043` gives ares three hooks, `Nintendo64::softwareRDP`: the RDP's
  command list, the VI reaching the start of a frame, and the picture. Unset,
  ares draws as before. `waterbox/software-rdp.cpp` sets them when the project
  asks for Software, and ares' own Vulkan path is then switched off.
- angrylion runs a command list when the CPU writes DPC_END, on the machine's
  thread, with one worker (its thread pool is replaced by
  `waterbox/angrylion-host.c`), and writes RDRAM as it draws. ares keeps RDRAM
  as angrylion reads it (host-order 32-bit words) but keeps the RSP's data
  memory big-endian, so a list sent from DMEM is read from a copy turned the
  right way round. SYNC_FULL calls ares' own `syncFull`.
- The VI's registers are copied for angrylion at the start of each frame, the
  current line from the VI's fields rather than through the register read,
  which makes the CPU catch up. The picture is 640 wide and 240 (288) lines
  progressive, shown twice each as paraLLEl-RDP's is, or 480 (576) interlaced.
  Fast VI is angrylion's unfiltered mode, stretched to 640; Bob Deinterlacing
  doubles the newest field, which `angrylion-rdp-plus/0001` lets it ask for.
- Everything angrylion keeps between calls is its own static memory, which is
  guest memory, so the sandbox's savestate carries it whole. ares' serializer
  (`captureState`, the native runner's `--rewind-at`) does not; Chimera never
  uses it.
- Init refuses a Nintendo 64 with no Vulkan bridge only when the renderer is
  Vulkan, and Chimera offers no bridge to a project that asks for Software.

Measured: Killer Instinct Gold (U) (V1.2) shows its logo, its title and Tusk
at frames 600, 1200 and 2400 with Software; it stayed black with TASEmulators'
copy (chimera#446), so that was the copy, not angrylion. At frame 1200 the
native reference, the sandbox offered no bridge, and the sandbox saving and
loading before every frame give the same digests. Against Vulkan on lavapipe
at frame 1200 the memory, sound and lag counts are equal and only the picture
differs; a movie is still not promised to play the same with the other
renderer, because the two reach RDRAM at different moments. helloworld-rdp at
frame 130 leaves the same RDRAM as TASEmulators' copy did. Natively, 1200
frames of Killer Instinct Gold take 19.8 s with Software and 27.0 s with
Vulkan on lavapipe, which is a CPU too; that says nothing about a real card.

#### The LOD fraction in one-cycle mode (2026-11-04)

With Vulkan, helloworld-rdp drew only its yellow background at frame 130 and
none of its five lines of text, from the first build with paraLLEl-RDP
(2026-11-02). Every run agreed with every other, so the tests that compare
runs passed. The letters are drawn in one-cycle mode, and their alpha is the
texel's alpha times the LOD fraction. The hardware works that fraction out
whenever the combiner in use takes it, and so does angrylion (`lodfracused`,
rdp.c). paraLLEl-RDP did so only in two-cycle mode: in one-cycle mode its
shader read a variable it never set. On lavapipe that was 0, so no letter had
any alpha; another card may put anything there, so the picture and RDRAM
could differ from card to card. `ares/0044` works the fraction out in
one-cycle mode as angrylion does. Upstream paraLLEl-RDP has the same code
(2024-11-09).

Measured: helloworld-rdp at frame 130 now gives the same picture as Software,
pixel for pixel, and the same RDRAM; with RDRAM shared with the device instead
of copied it was just as wrong, so the copying was not the cause. The 16-bit
build of the same test draws in copy mode, was right before and is unchanged.
Killer Instinct Gold, Super Mario 64, Ocarina of Time, Banjo-Tooie, Pokemon
Stadium and Rogue Squadron give the same picture and memory digests at frame
1200 with and without the fix: none of them used the broken case by then. The
test script now checks that Vulkan draws the text, and that Vulkan and
Software draw the same picture.

### 2. The recompilers

ares recompiles both the CPU and the RSP through sljit. Until 2026-10-19 this
core forced its interpreters on, on the belief that generated code could not
be shown to replay. It can (chimera#315, the owner decided to ship it, with
the recompiler as the default):

- **The code is guest memory.** sljit's buffer is memory the guest maps and
  writes, so miniBox's savestate carries it with everything else, and a
  machine put back to a frame runs on with exactly the code it had.
- **Measured on Super Mario 64, 1200 frames** with Start and A pressed: the
  sandbox is the native build at every frame checked; a state saved and loaded
  before every frame is the straight run; a state put back at frame 700 (and
  at 100, 400, 1000) runs on to the straight run's exact end. 10.2 s against
  the interpreter's 28.1 s in the sandbox, about 118 frames a second against
  43.
- **One trap, and only in the tests.** ares empties the recompilers' caches
  whenever it serialises the machine, and its results depend on when the cache
  was last emptied. Chimera never asks ares to serialise (its states are the
  sandbox's), but the test runners' "state" digest does: two runs compare only
  when they take their digests at the same frames, which every leg does.

The interpreters are still there, chosen by the setting **n64Cpu**
(`recompiler` by default, or `interpreter`). The two time instructions
differently, so they are two machines: a movie needs the one it was made with,
and a project made before the setting existed was made with the interpreter.
`patches/ares/0002` makes ares' `Accuracy` switches build options
(`WANT_CPU_INTERPRETER`, `WANT_RSP_INTERPRETER`); both are now off by default,
so the recompilers are built in, and machine.cpp sets ares' "Recompiler" option
from the setting. A state holds generated code for the computer that made it,
so a state from a newer processor may not run on an older one; a movie, which
starts from power-on, always does.

### 3. Time and entropy

Two seams, both of which make a movie unreplayable if left open, and one of
which was invisible until the gate was pointed at it.

- **The cartridge clock.** ares' N64 RTC calls `time(0)` and `localtime()`
  directly - the host's wall clock and the replayer's timezone. `patches/ares/0005`
  turns that into `Nintendo64::rtcEpoch`, a number the frontend states (the
  `initialTime` setting) and a movie records, read as UTC.

- **Power-on entropy.** Real RDRAM powers on with random timings and ares models
  that, seeding its RNG from `clock()`. This needed no patch - ares already has
  a `Deterministic Entropy` option - but it is off by default, and with it off
  **the same run produced a different machine every time**. Only the picture and
  the audio happened to agree, which is exactly the sort of thing that looks
  fine until a movie desyncs. `machine.cpp` sets it, and the gate has a leg
  whose whole job is to notice if that ever stops happening.

## What else the patches are for

Twenty-five patches, all small. Six of them are things that are simply *wrong*
upstream in a build like this one, and are worth offering back. The table below
is the first eleven; the rest are named where the thing they do is explained.

| patch | what |
| --- | --- |
| `ares/0001` | `System::run` calls `vulkan.load` outside the `#if defined(VULKAN)` guard, so a software build does not compile. |
| `ares/0002` | the interpreters become a build option. |
| `ares/0003` | the video interface stopped tracking its dither-filter bit (VI_CONTROL bit 16) when ares handed the VI to paraLLEl-RDP; a game reading VI_CONTROL back sees it. |
| `ares/0004` | retired 2026-11-02: the angrylion graft, gone with angrylion. |
| `ares/0005` | the RTC's clock becomes a seam. |
| `ares/0006` | **RDRAM's hidden bits.** The ninth bit of each RDRAM byte was the Vulkan renderer's memory, borrowed by the CPU. The machine owns the CPU's view of it, which puts it in savestates and makes it depend on no device; the RDP keeps its own (see "The renderer"). |
| `ares/0007` | `nall::Path::user()` dereferences `getpwuid()` without checking it. There is no passwd database in a sandbox. nall's own `inode.hpp` null-checks the identical call, so this is an oversight rather than a design. |
| `ares/0008` | the analogue stick is the byte, not a deflection - see below. |
| `ares/0009` | `nall/decode/mmi.hpp` has no include guard, so including mia and the PC Engine together defines it twice. Only a build with more than one machine in it ever sees this. |
| `ares/0010` | **nothing depends on the host's entropy** - see below. |
| `ares/0011` | **the picture is drawn on the machine's thread** - see below. |
| `ares/0032`-`0042` | paraLLEl-RDP as this core needs it - see "The renderer". |
| `ares/0043` | hooks for a renderer outside ares, which the Software renderer (angrylion) uses - see "Software, beside it". |
| `ares/0044` | paraLLEl-RDP works out the LOD fraction in one-cycle mode, as the hardware and angrylion do - see "The LOD fraction in one-cycle mode". |
| `angrylion-rdp-plus/0001` | angrylion says which field of an interlaced picture is newest, for Bob Deinterlacing. |

Two of the later ones are a pair and are easy to mix up. `ares/0024` **refuses**
the machines this core does not offer: mia would otherwise build them a pak out
of firmware compiled into ares, which is not ours to carry, and a pak missing
its boot ROM makes a machine that runs zeros. `ares/0025` is the other half -
the machines this core DOES offer, reading the user's own files instead of those
blobs, plus the Super Famicom's game databases.

That split is not cosmetic. For a while the un-stubbing lived only in the
submodule's working tree and in no patch at all, so a fresh clone got the stubs
back and the Super Famicom and the 32X refused to load with nothing to say why.
The check that catches it is one command: check out the pin into a scratch
worktree, apply every patch in order, and diff it against `extern/ares`. The
answer has to be empty.

### Two that only a second machine could have found

Both were invisible while this core was a Nintendo 64 core, and both would have
made every other machine unusable.

**Entropy** (`ares/0010`). ares seeds its generators from `nall::randomSeed()`,
which asks the host for real entropy, and those generators decide what a
console's uninitialised memory holds at power-on - a Game Boy's wave RAM, for
instance. So the same Game Boy run produced a **different machine every time**,
while its picture and its audio agreed perfectly. Worse, the seed comes from
`getrandom`, which miniBox forbids: the sandbox would have been *constant* and
the reference *random*, and the two would have disagreed for a reason nobody
would go looking for. The seed is now a fixed number under
`CHIMERA_DETERMINISTIC_SEED`, in both flavours.

**Threading** (`ares/0011`), which bit twice and differently.

ares draws on a second thread and hands frames over through a condition variable
with a **timed wait**. A waterbox has one thread, so the Game Boy's first frame
parked it and the core hung - exactly the trap `porting-a-core.md` warns about.

The PlayStation then failed in the far nastier way. Its GPU rasterises on a
thread of its own (`Accuracy::GPU::Threaded`), and a thread that never runs does
not hang anything: the queue simply fills, every register ends up exactly where
it should be, and **not one pixel is drawn**. The whole four-megabyte machine
state matched between the two flavours except the contents of video memory, and
the sandbox's picture was the noise it had been filled with at power-on. That
looks like a broken renderer, and it is a missing thread.

Both are off under `CHIMERA_SINGLE_THREADED`, in both flavours - the reference
must be single-threaded too, or the two are not running the same program.

**Still threaded, and therefore unusable here**: the LaserActive video prefetch
in `md/mcd/megald.cpp` and `pce/pcd/ldrom2.cpp`. Neither is reached by the
machines this core offers - they are the Mega LD and PC Engine LD media - but
anybody adding those will meet this section again.

## The shape of the code

    waterbox/machines.h        which machines this core offers, and how to build each
    waterbox/machines.json     ares' own account of them - GENERATED
    waterbox/machines.inc      what each declared input binds to - GENERATED
    waterbox/machine.{h,cpp}   the emulated machine, and nothing about how it is driven
    waterbox/waterbox.cpp      the guest ABI over it - the core the frontend loads
    waterbox/run-native.cpp    the same machine, outside the sandbox
    waterbox/gate-harness.h    the schedule, shared by both drivers
    waterbox/run-wbx.cpp       the sandbox driver the gate uses

The point of `machine.{h,cpp}` is that "native and sandbox agree" is a claim
about the **sandbox**, not about two hand-written adapters that happen to look
alike. The same file is compiled into both, and `gate-harness.h` means both are
driven by one loop, one option parser and one digest.

### Adding a machine

A row in `machines.h` - ares' name for it, mia's name for it, the function that
builds it, and how big its picture gets - and then regenerate. That is the whole
of it, because everything a movie depends on is asked of ares rather than typed:

    build/meson-native/waterbox/gen-machines > waterbox/machines.json
    ./waterbox/gen-config.py

`gen-machines` builds each machine, walks ares' node graph for the inputs of
every device the core offers, and records the **path** of each one.
`gen-config.py` turns that into the guest's binding table, the frontend's
`machines[]`, and the default keybindings. The gate regenerates both and diffs.

That last part is the reason for all of it. **The order of a controller's
buttons is the wire format a movie is written in**: index 7 has to mean the
same button next year as it did when the movie was recorded. Typing it out
twice - once for the guest, once for the package - is a promise that decays
silently. Deriving it from the emulator means a newer ares that renames or
reorders a button fails the gate instead of renumbering somebody's run.

### mia, and why the other machines are cheap

ares' media layer, `mia`, is what turns a file into the "pak" a machine loads:
it reads the cartridge, works out its region, its save chip, and for the
Nintendo 64 its CIC variant (by computing the IPL2 checksum over the boot code -
real detection, not a table of CRCs). It is compiled with `MIA_LIBRARY`, which
is upstream's own switch for using it without its GUI.

Using mia rather than a hand-rolled loader is the decision that makes a machine
a table entry.

### The Nintendo 64 boots without Nintendo's boot ROM (user-asked, 2026-09-10)

ares distributes the PIF and CIC boot ROMs as compiled-in resources and mia hands
them to the machine, so this package used to contain them - inherited, not
chosen, and Nintendo's. They are gone (`patches/ares/0018`), and the machine
boots from `PIF::bootHLE` instead.

**What a boot ROM does, and which parts of it were ever Nintendo's.** A Nintendo
64 starts executing the PIF-NUS ROM: it talks to the cartridge's CIC, then copies
the cartridge's OWN boot code - IPL3, the first four kilobytes of the ROM - into
the RSP's data memory and jumps to it. IPL3 does the rest, and IPL3 comes with
the game. So the only part that had to go was the sixteen hundred instructions
that do the copying, and the state they leave behind.

**The PIF's half of the boot is not skipped.** `hle.cpp` already had a faithful
high-level PIF - the CIC handshake, the seeds, the checksum comparison - which
ran while the boot ROM drove it. `bootHLE` drives that same state machine from
the other side, so the CIC really is consulted and the checksum really is
compared. It stops where the real thing stops: with the command byte at 0xf0 and
the boot not yet terminated, because IPL3 sends the termination itself, seconds
later, and the timeout that punishes it for not doing so is already ticking.

**Every value in it was measured.** `run-native --boot-probe` prints everything
the machine can see at the instant the boot hands over. The register set was read
off a real boot rather than copied from another emulator's table, which is how
two mistakes were caught that a table would have hidden: the cartridge header is
NOT copied into data memory (the boot starts at 0x40, which is why the entry
point is 0x40), and the value the boot ROM writes to Config differs in its top
nibble from the value that reads back.

**A gate leg keeps it honest.** With a PIF ROM in `tests/firmware/pifNtsc`, the
gate boots the same cartridge both ways and requires the difference to be exactly
what an HLE boot cannot reproduce, BY NAME: the cycle counter, the two
free-running clocks, the boot ROM's scratch space in RSP instruction memory, the
registers its checksum loop left behind, and a serial transfer caught halfway. A
new difference appearing is the leg's whole reason to exist. It skips where there
is no ROM to compare against, which is everywhere but a developer's machine.

**The boot ROM's loop in the RSP (user-decided, 2026-11-02, chimera#434).** The
boot ROM runs from the RSP's instruction memory and leaves its code there. IPL3
never reads it, except on a cartridge with a CIC-NUS-6105 chip, which runs the
first eight words again after the boot: a loop that waits for the PIF and reads
the CIC's seed. Without them Banjo-Tooie stopped on a scene with no characters.
`patches/ares/0030` writes those eight words (32 bytes of Nintendo's code, the
same words mupen64plus's boot writes) at the start of instruction memory. The
owner decided to carry them; they are the only part of the boot ROM this core
does. Measured: a real NTSC boot leaves exactly these words for Banjo-Tooie,
Killer Instinct Gold and Ocarina of Time, and `patches/ares/0031` makes
`--boot-probe` print them one by one, so the gate's comparison checks them.
The same comparison, run on these games, found one more difference
the helloworld cartridge the gate boots cannot show: with a 6105 the real
boot leaves register t8 at 2, and the HLE boot left 0. It is set now, and the
three games' boots differ from a real one only in the expected scratch. No
PAL boot ROM was measured; the same words and t8 are written for PAL.

**What this costs.** A run recorded here is a run of a machine that started at
IPL3, about ninety frames earlier than one that started at power. It is not
interchangeable with a run recorded against a real boot ROM, and no movie made on
this core predates the change. An HLE boot also starts cartridges whose checksum
a real console would reject, which is a difference in the useful direction.

### The core carries no firmware but ares' own (user-asked, 2026-09-10)

The Nintendo 64's was not the only one. ares compiles console boot ROMs in as
resources and a package built from it carried the lot: Game Boy and Game Boy
Color, both WonderSwans, the Pocket Challenge V2, the ZX Spectrum and the 128,
the Mega Drive's TMSS and the SVP chip's ROM, the 32X's three, and thirteen Super
Famicom coprocessor ROMs for a machine this core does not even offer. Somebody
else's, every one.

They are gone. `mia/resource/resource.bml` now lists the five game databases and
nothing else, because those ares wrote itself.

**Three kinds of consequence, and they are not the same.**

- **Machines this core does not offer** - the 32X, the Mega CD, the Mega LD, the
  Super Famicom, the Pocket Challenge V2, the ZX Spectrum 128 - now refuse to
  load rather than build a machine out of a boot ROM full of zeros. A pak
  missing its firmware makes a console that runs nothing and says nothing.
- **Machines that need one and are offered** - Game Boy, Game Boy Color, both
  WonderSwans, the ZX Spectrum - ASK for it, the way the Game Boy Advance and
  the PlayStation always have. Twelve of the twenty-one now do. The package
  declares each by id, size and SHA-1, and Chimera resolves it and pins it.
- **One capability actually lost.** Virtua Racing's SVP chip has a 2KB ROM that
  most cartridge dumps leave out, and mia used to splice in a compiled-in copy.
  That game now needs a dump that already contains it. The Mega Drive's TMSS
  went too and costs nothing: this core never turned TMSS on, so the machine
  read that ROM into a buffer it never mapped.

**What CI can prove got smaller, and it is worth being honest about.** Without a
Game Boy boot ROM the six Game Boy legs skip on a public runner, so CI proves
fourteen legs where it proved twenty. Everything the Nintendo 64 proves is
untouched - equivalence on all four digests, the savestate round trip, the same
run twice, input, the refresh rate, and the picture pixel-exact against real
hardware - because that machine needs no firmware at all now. Giving the Game
Boy an HLE boot the way the Nintendo 64 got one would win those six back, and
nobody has done it.

**A leg that had been passing for the wrong reason.** Taking the Game Boy's boot
ROM away made every Game Boy leg fail to initialise, and the gate went on
reporting PASS - because it compared the native run's output against the
sandbox's, and both were the same empty failure. `is_digest` now refuses to pass
a leg whose runs produced no digest. That hole was there from the beginning and
nothing had ever stepped in it.

### How a machine's state is compared

Three digests, and the third is the one that matters.

**Video** and **audio** are the frames and samples a run produced. They are
what a person would notice, and they are not enough: a machine can differ in
ways that take a while to reach the screen.

**Memory** is what ares publishes to its own debugger, exported as Chimera
buses (`GetBusCount`, `PeekBus`) - a Game Boy's WRAM, HRAM, VRAM, OAM. Every
ares machine has these, which is why they are here, but they are only the memory
ares happens to *name*. The Nintendo 64 additionally publishes blocks, which is
what a fast digest wants.

A memory tool (RAM Search, RAM Watch, the Hex Editor) is offered only the buses
(chimera#288). The blocks are ares' storage, with each 32-bit word's bytes in
the host's order; the buses read the console's own order. Most have the same
name, so RDRAM was listed twice and the two copies disagreed on every value
wider than a byte. The blocks say they are hidden (`GetMemoryDomainHidden`) and
stay for the digests; the buses come in the blocks' order, RDRAM first; and
`ReadBus` hands out up to 64 KiB of a bus at once, so a search over the 8 MB of
RDRAM is not eight million calls into the sandbox. The gate's "each memory
listed once" test holds all three.

**State** is the whole machine, as ares serialises it. This is the strong
comparison, and it earned its place immediately: on the Game Boy the buses were
byte-identical across three different runs while the state digest differed every
time - which is how the entropy bug above was found. A digest that only reads
the memory somebody remembered to name is a digest that agrees when it should
not.

## The gate

`waterbox/run-gate.sh`, thirty legs, a few minutes. It runs anywhere, CI
included, because the content is free: **PeterLemon/N64** test ROMs (Unlicense)
and **libbet** (Zlib), a real Game Boy homebrew. This core is in the "upstream
ships something free" category of `porting-a-core.md`.

What the legs prove, in the order they matter:

1. **native == sandbox**, on every digest, over nine runs across four machines
   including ones with buttons held and the stick over.
2. **every machine is what ares says it is** - all twenty-one rebuilt, their
   inputs re-enumerated, and the committed declaration diffed against them. A
   runner without the console BIOSes checks the fourteen it can and says which
   seven it skipped.
3. **the machine survives a savestate**, saved and reloaded before every single
   frame, digests unchanged.
4. **the same run twice is the same machine**, for both validated machines. This
   is the entropy leg, and it fails loudly if the seed ever comes unpinned.
5. **the refresh rate is the machine's own**, not a flat 60 - and where
   `machines.h` declares a rate for a machine that cannot say in time, the
   declaration has to equal what the machine reports once it is running. This
   is the one thing no digest can see: a digest is per frame, and a frame is a
   frame whatever rate it is played back at.
6. **input reaches the machine**: on the N64, idle, A and Start each produce a
   different machine, and so do three different stick positions; on the Game
   Boy, idle, A and Start. Without this a leg could pass with the input wire cut.
7. **the stick is the byte**, seven positions compared against what the
   controller actually reported.
8. **the picture is the one the hardware draws**: `helloworld-cpu` compared
   **pixel for pixel** - all 76800 of them, exactly - against PeterLemon's
   capture from a real console, with the video interface's filtering off.
9. **somebody else's test suite says the CPU is right**: the Game Boy Advance
   runs jsmolka's ARM tests and the gate READS THE SCREEN for the verdict
   (`waterbox/tests/read-verdict.py`). Reading a picture to run a test suite is
   roundabout, and it is the only way a test ROM has to talk - which also means
   this leg cannot pass by agreeing with another run of itself, the way a digest
   comparison can.

Those last two are worth more than they look: they are end-to-end checks against
something outside this repository, rather than against ourselves.

## What is proven and what is only declared

This distinction is the honest part of a twenty-nine-machine claim, so it gets its
own heading. There are three tiers, and the middle one is new: a machine can be
checked against a real commercial game on this developer's machine without that
check being something the gate can carry, because the game may not be
redistributed.

### Proven by the gate

A real program runs and the gate compares every digest between the two
flavours, on content anybody may have:

- the **Nintendo 64**, whose picture is compared pixel for pixel against a
  capture from real hardware;
- the **Game Boy**, running a whole homebrew game;
- the **Game Boy Advance**, which passes **jsmolka's ARM test suite** - and the
  gate reads the verdict off the screen rather than comparing a digest, so that
  leg cannot pass by agreeing with itself;
- the **PlayStation**, which reaches its BIOS shell with nothing in its drive.

Beside those, twelve machines run the gate's three legs - reference against
sandbox, a savestate every frame, and a return to a frame the machine has left -
on content this developer owns and the repository may not carry
(`tests/local/<machine>/`, skipped where it is empty): the Neo Geo Pocket Color,
the PC Engine, the SuperGrafx, the Super Famicom, the 32X, the MSX, the MSX2,
the Mega CD, the PC Engine CD and the Mega CD 32X.

### Proven against a real game, off the record

Fifteen machines have run a real commercial cartridge here with **native ==
sandbox on every digest** - video, audio, memory and the whole serialised
machine. The ROMs are not this repository's to carry, so the gate cannot say
this; it is written down instead:

| machine | game | speed |
| --- | --- | --- |
| Nintendo 64 | Super Mario 64 | 46 fps (0.76x) |
| Famicom / NES | AccuracyCoin | 278 fps |
| Game Boy | A Fairy Without Wings | 324 fps |
| Game Boy Color | Air Traffic Controller | 323 fps |
| Game Boy Advance | Another World | 193 fps |
| Mega Drive | Amy Rose in Sonic the Hedgehog | 192 fps |
| Master System | Galactic Protector | 441 fps |
| Game Gear | Frogger | 467 fps |
| SG-1000 | Monaco GP | 823 fps |
| Atari 2600 | Alien | 307 fps |
| WonderSwan Color | Saint Seiya | 892 fps |
| ColecoVision | Carnival | 881 fps |
| Neo Geo AES | Samurai Shodown IV | - |
| Neo Geo Pocket Color | Baseball Stars Color | - |
| PlayStation | Ganbare Goemon (a .cue disc) | 23 fps |

Super Mario 64 matching byte for byte between the reference and the sandbox is
the strongest thing anybody has asked of this core so far.

**A Neo Geo romset is identified by its FILE NAME**, not its contents: mia looks
the set up in its database by the name of the zip. `samsho4.zip` works and
`game.zip` does not. A project keeps the file's own name, so this is only a trap
for anybody writing a test.

### The Neo Geo's DIP switches belong to a machine this core has not got

ares declares seven settings on the Neo Geo - Settings Mode, Two Coin Chutes,
Normal Controller, Multiplayer, Free Play, Freeze and a Communication ID - and
they are its DIP switches: they go straight into REG_DIPSW. **On an AES nothing
ever reads that register.** Traced over 900 frames of two commercial games, it
is read zero times. The AES is a home console and has no DIP switches to set.

The machine that reads them is the **MVS**, the arcade board, and ares has it -
but it does not run here yet, and the reason is worth writing down because it is
one chip:

- mia never supplies the board's own fix-layer tile ROM. `NeoGeo::System::power`
  reads `static.rom` on an MVS and nowhere else; it is `sfix.sfix`, and without
  it `srom` is never allocated and every character the BIOS draws comes out of
  whatever the tile memory held. The machine looked dead.
- **ares has no uPD4990A.** The real-time clock is commented out - REG_RTCCTRL
  does nothing and REG_STATUS_A bits 6 and 7 are hardcoded to zero - and the MVS
  BIOS spins on the time pulse for ever, about a thousand reads of REG_STATUS_A
  per frame. Feeding it a toggling pulse gets straight past it to a clean
  `CALENDAR ERROR` on screen, which is both the proof that the fix ROM was the
  other half and the proof that the clock is all that is left.

So the MVS is one chip away and the AES is not the machine anybody wants the
switches on. Left out rather than shipped half-working.

### Declared, and not to be trusted yet

- **MSX**: its database is compiled in now, but there is no MSX ROM to hand, so
  it has still never run anything.
- **MyVision**: no ROM for it exists anywhere to hand, so it has never run
  anything.

### Known broken

- **ZX Spectrum**. It loads a tape, draws, and its video, memory and whole
  machine state are identical between flavours - but its **audio is not
  reproducible natively**: three runs of the same tape gave two different audio
  digests. It also corrupts the heap, which shows up as a crash in
  `ZXSpectrum::Tape::unload()` when the machine is torn down. Both point the
  same way - something in the tape path reads memory it does not own. A machine
  whose sound changes between runs cannot carry a movie, so this one is listed
  and disowned rather than counted.

### Different for a reason, and understood

- **Atari 5200**. Its video, memory and whole machine state are identical
  between the two flavours, and each flavour is perfectly deterministic - but
  the **audio differs between them**. The POKEY's DAC builds its 325-entry mix
  table with `exp()`, and musl's `exp` and glibc's do not round identically, so
  the table differs in its last bits and every sample after it does too.

  That is a libc difference, not a sandbox one, and it is worth stating plainly
  because it will recur: **any machine that builds a table with libm will do
  this**. What a movie depends on is the guest, which is self-consistent; what
  the gate would like is for the reference to agree, and it cannot while the two
  link different maths libraries. Making it agree means computing that table
  without libm, which is a patch nobody has written.

- **The Mega Drive's picture is 1280 across.** ares renders its VDP into a
  buffer four times as wide as the machine's 320, because a Mega Drive's
  shadow/highlight and its H32/H40 mixing happen between pixels; `setScale(0.25,
  ...)` is how ares' own frontend puts it back. Sampled over a frame of a real
  game, **98.3% of every group of four is identical and 1.7% is not** - so
  dividing by four in the core would be lossy, and it is handed over as ares
  drew it. The package declares 292x224 as the virtual size, which is what
  Chimera displays it at, so the picture is right; what it costs is a recording
  four times wider than the machine. Worth revisiting if anybody minds the file
  size more than the last 1.7%.

- **The Mega Drive's audio runs 0.18% short** of what its refresh rate asks for
  - 734.6 samples a frame against 735.95. Both its streams are short on their
  own (-0.07% and -0.18% measured separately), so it is ares' own thread timing
  and not the mixing above it; every other machine measured is within 0.06%, and
  most within 0.015%. Over an hour it is about six seconds of drift in a
  recording, which is worth knowing and has not been chased upstream.

- **The Nintendo 64 emits audio at half rate for its first sixty frames**, 371
  samples a frame instead of 735, until the game programs the AI. Chimera's A/V
  writer is audio-driven and drops a video frame when too little sound arrives
  with it, so a Super Mario 64 recording is **thirty frames shorter than the
  movie** and its frame numbers do not line up with the movie's until the game
  has booted. The recording itself is right - 210 video frames and 154374
  samples are both exactly 3.5 seconds - and this is what BizHawk does too. It
  is stated here because "the video is thirty frames short" looks like a fault
  and is not one.

- **The Nintendo 64 reports a flat 60Hz** where every other machine reports its
  own. ares hints 60 there itself, with `//TODO: More accurate refresh rate
  hint` beside it, so the core has nothing better to pass on. Its audio implies
  about 59.82Hz. 60 is also the figure mupen and BizHawk record N64 movies at,
  which is the same convention the analogue stick follows above, so the two
  agree by accident and there is nothing to fix until ares fixes it.

- **A Game Boy frame is sometimes two frames long.** When a game switches the
  LCD off, ares refreshes the screen late, and that frame carries twice the
  audio. Real, and both the picture and the sound are right; it simply means a
  frame is not a fixed length of machine time on any of these machines, which is
  why the audio is drained per frame rather than counted.

### Absent

Nothing is now absent for want of a BIOS - Sergio supplied the Atari 5200, Neo
Geo and Neo Geo Pocket ones and all four machines were added.

The **Saturn** is a stub upstream - one file - so it is not a machine anybody
could offer.

The **Super Famicom**, the **32X** and the **MSX2** are in, each because
somebody supplied the firmware ares would not carry: the SPC700's sixty-four
byte IPL, the 32X's vector table and two SH-2 boot ROMs, and the MSX2's main and
sub ROMs. A game that carries a coprocessor - the DSP-1 of Pilotwings, the CX4
of Mega Man X2 - needs that chip's own ROM as well, and the firmware declaration
cannot yet say "required only for some cartridges"; those games are refused
rather than run wrong.

The **PC Engine** is in, and what kept it out was not what this said. It does
not crash for want of a cartridge: ares' PC Engine has two video
implementations and chooses between them at RUN time through an option, so
until `option("Pixel Accuracy", ...)` names one, `VDPBase::implementation` is a
null pointer that `System::load` calls straight through. Naming it before the
load is the whole fix (machine.cpp, and gen-machines which builds every machine
to ask what it is made of). The **Super Famicom** is still out and is worth
checking for the same kind of cause rather than the symptom.

### What a sandbox had to be taught along the way

Three shims in `waterbox/guest-syscalls.cpp`, each found by a machine failing:

- `mkdir`, `rmdir`, `unlink`, `rename`, `chmod`, `symlink`, `readlink`,
  `getcwd` - a read-only, empty filesystem, which is what mia is looking at.
- **`access`**, which musl turns into a syscall the sandbox does not answer at
  all, so the guest trapped rather than hearing "no". It has to answer
  *truthfully*: a flat "nothing exists" satisfied mia hunting for its databases
  and then broke every machine that checks the cartridge it was just handed.
  What exists in a core is what the host mounted, so the shim opens the name and
  says whether that worked.

And two things mia itself had to be taught, both because a core has no disk:

- **its game databases travel with it** (`patches/ares/0013`). mia reads
  `Database/<machine>.bml` off a filesystem, and without it cannot answer
  questions a game file does not answer for itself: which of two wirings a 16KB
  Atari 5200 cartridge uses, what board a Famicom cartridge really has, or what
  a Neo Geo romset is at all. The five those machines need are compiled in;
  carrying all twelve would be weight for nothing.
- **an archive that cannot be mapped is read** (`patches/ares/0014`). nall opens
  a zip by memory-mapping it, and a sandbox has no address space to map a
  mounted file into - so a Neo Geo romset could not be opened at all. It falls
  back to reading the file, which costs its size in memory and works anywhere.

And one thing libco had to be taught, because a sandbox watches memory:

- **a coroutine stack says it is a stack** (`patches/ares/0015`). libco gives
  every emulated component its own stack and took them from `malloc`, which
  makes them memory the sandbox believes is ordinary. It protects ordinary
  memory to see what a frame writes, and on Windows a protected page that the
  stack pointer is in cannot report its own fault - the kernel delivers an
  exception by writing to that very page - so ares died on its first frame
  there. `co_create` asks for `MAP_STACK` now and the sandbox handles them as
  what they are. It costs history size on Windows, where a stack is never clean
  and so goes into every delta: 700 frames of Game Boy is 268MB against 110MB
  on Linux.

## The PC Engine, the TurboGrafx-16 and the SuperGrafx

One machine under two names and one that is genuinely different.

A TurboGrafx-16 IS a PC Engine; the only thing ares' NTSC-U and NTSC-J
configurations disagree about is a pair of registers on the CD system cards,
which a core offering HuCards never reaches. So they are one entry, `PCE`,
labelled for both and built as NTSC-U because ares calls that the more
compatible of the two. The **SuperGrafx** has a second video display controller
and a chip that mixes the two, reads its own extension and has its own mia
medium, so it is its own entry - the same relationship the Neo Geo Pocket Color
has with the Neo Geo Pocket.

Both need no BIOS: a HuCard is the whole machine. The picture is 1176x263 with
overscan showing, which is the widest buffer ares hands over, and 258x218 is
what it is meant to be seen as - ares scales this machine's width by a quarter,
so the numbers follow the Mega Drive's convention rather than the raw buffer's.

Proven on a USA HuCard, a Japanese one and a SuperGrafx title: native against
sandbox byte for byte, a savestate every frame, a rewind to a frame the machine
had left, and fifteen rerecord points through the frontend - play, go back,
edit, replay - all exact. The content is somebody's property, so those legs read
`tests/local/<machine>/` and are skipped where it is empty.

**The CD is in now.** See "A machine may have more than one slot" below.

## A machine may need more than one BIOS file

`Spec.firmware` names one, which was enough until the 32X: it needs a vector
table for the 68000 and a boot ROM for each of its two SH-2s, and an MSX2 needs
a main ROM and the sub ROM it calls into. `extraFirmware` lists the rest,
null-terminated, and mia takes them all at once through `loadMultiple` - its own
interface, which upstream already uses for exactly this. Each is declared in the
package separately, so the frontend asks for all of them and mounts each under
its id, and the gate mounts them the same way (`extra_firmware_for`).

`extraFirmware` is the LAST field of the Spec on purpose: every entry in that
table is positional, and a field added in the middle would quietly re-point the
ones after it.

## A machine may have more than one slot

Every machine up to here had one: whatever asked for a pak and was not the
system itself was asking for the medium. Three machines broke that, each in its
own way, and between them they are the CD add-ons.

**A Mega CD has a disc tray AND a cartridge slot** - the slot takes the RAM
cart - and handing the disc to whichever asked first put a CD image through a
cartridge reader. `Spec.mediumNode` names the node the medium belongs to and
anything else is handed nothing, which ares reads as an empty slot. That is
ares' own answer for these machines; its front end routes by node name for
exactly the same reason.

**A PC Engine CD's BIOS is a cartridge.** A TurboDuo is a PC Engine with a
System Card in the slot and a disc in the tray, and the card is an ordinary
HuCard - mia reads it as a "PC Engine" MEDIUM, not as part of the system pak.
So the machine wants three paks where every other machine wants two.
`Spec.firmwareMedium` is mia's name for the medium the card is read as and
`Spec.firmwareNode` the node that receives it; when they are set the system pak
loads with no file at all, because the BIOS is not the system's to hold. Which
card is mounted is the user's choice rather than ours: a Super CD-ROM2 game
needs System Card 3.0 in the right region, an early CD-ROM2 game runs on any of
them, and a Games Express disc needs the Games Express card. A disc that stops
at PUSH RUN BUTTON is usually asking for a later one.

**A Mega CD 32X is both add-ons at once**, so it wants both sets of boot code:
the drive's BIOS and then the 32X's three. That is `extraFirmware` doing what it
already did, with mia's `mega-cd-32x` un-stubbed to read four user files rather
than ares' compiled-in blobs.

`mediumNode`, `firmwareMedium` and `firmwareNode` are appended at the END of the
Spec, for the reason `extraFirmware` was: the table is positional.

### The gate had to learn that a medium is not one file

A disc is a cue sheet that names a track file per track, and the sheet alone
loads nothing. So `tests/local/<machine>/` may now hold a DIRECTORY, and the
whole set travels together: every file in it is linked into the work dir under
its own basename, which is exactly how the sheet refers to its tracks, and the
medium keeps its real name rather than becoming "rom". Linked rather than
copied, because a disc image is hundreds of megabytes and each leg would
otherwise pay for it twice.

Worth knowing: a mounted file lives in host memory for the life of the run. A
286MB PC Engine CD image costs about 820MB of resident memory in the gate's
runner. Nothing about that is new - it is how `wbx_mount_file` has always worked
- but a disc is the first medium big enough for it to be worth saying.

## A cartridge may have a slot of its own

A Super Famicom cartridge is not always the end of the chain. A BS-X cartridge
takes a Satellaview memory pack, a Sufami Turbo cartridge takes one or two
minicarts, a Super Game Boy takes a Game Boy cartridge. The base cartridge is an
ordinary medium in the console's slot; what goes INTO it is a second medium of a
different kind, read by a different mia medium and answered at a different node.

`Spec.subSlots` is that list, and which entry applies is decided by the second
file's EXTENSION, because one machine offers three and the file is what says
which. The package asks for it through a second file slot (`subcart`), exposed
only on the machines whose cartridges have one and never required.

Two things about the ORDER, both of which bit:

- A slot on the cartridge only exists once the cartridge does, and the sweep
  that allocates every medium port walks the tree as it was before that. So the
  second cartridge goes in afterwards, by the port path the SubSlot names -
  which is relative to the cartridge rather than to the machine.
- A base cartridge WITHOUT that slot is refused and says so. An ordinary Super
  Famicom game silently ignoring the second file is how somebody spends an
  afternoon wondering why nothing changed.

The Satellaview runs: the BS-X cartridge with `Super Puyo Puyo (Japan).bs` in it
reaches the BS-X title screen, the pack is in the machine's state, and the three
local legs pass. It needed two more of ares' own databases compiled in (BS
Memory and Sufami Turbo) beside the Super Famicom's.

The **Sufami Turbo** is the same mechanism and is not proven, for one reason: the
base cartridge. A .st minicart goes into the Sufami Turbo cartridge, and that
cartridge's own ROM is not in this developer's collection. Nothing in the core
is waiting on anything else.

2026-10-15 (owner: "let's unblock Sufami Turbo and 64DD; I'll bring you the
required roms later"): the Sufami Turbo cartridge has TWO minicart slots, and
some games link two minicarts. The subcart slot now takes two files: the first
.st goes into slot A, the second into slot B (a slot an earlier file took is
not offered again). Both minicart nodes are called "Sufami Turbo Cartridge",
so a request for a medium is answered by the node's name AND the slot it sits
in. The Satellaview's three local tests still pass through the new code; the
Sufami Turbo's (tests/local/ST and ST-sub) say SKIP until the base cartridge
and minicarts are here.

Later that day the owner's cartridges arrived: "SuFami Turbo (Japan).sfc" (the
base cartridge, 256 KB) and SD Gundam Generation minicarts, a series whose
games link two. With one minicart (Zanscare Senki) the game starts and plays
its introduction; with two (Zanscare Senki in A, Ichinen Sensouki in B) the
game shows its linked-mode text instead, so the second cart is seen. The three
local tests run on the base cartridge with both minicarts and pass: native ==
sandbox, a savestate every frame, and a return to a frame it left.

## A Nintendo 64DD is not one line (tried, 2026-09-11)

It looks like the Mega CD: the same machine with a drive under it, the disk
routed to the drive by `mediumNode`, the IPL as firmware. It is a table entry,
and it segfaults before the first frame.

`PIF::bootHLE` reads the CARTRIDGE - it copies IPL3 out of the ROM header and
programs the bus timing from the first four bytes - and a 64DD booting from its
own IPL has no cartridge at all. That is our patch 0018 (a Nintendo 64 boots
without Nintendo's boot ROM) meeting a machine it was not written for: ares
itself boots a 64DD through a real PIF ROM, which is exactly the thing this core
does not carry.

So the 64DD needs either Nintendo's PIF ROM or an HLE boot for the disk drive's
own path, and a disk image to test with, and this developer has none. Left out.

2026-10-15: the HLE boot for the drive's path is written, and the machine is
in the table, waiting only for the owner's IPL ROM and a disk:

- Patch 0027: with a drive and no cartridge, PIF::bootHLE does what the boot
  ROM does when the cartridge slot is empty - IPL3 and the bus timing come
  out of the drive's IPL ROM, osRomType (s3) is 1, and the bus address is
  left after the IPL ROM (0x0600'1000). ares already chose the drive's CIC
  (8303, seed 0xDD) for a machine with no cartridge.
- The segfault was a second thing as well: the core opened every slot that
  takes no device, and an opened N64 cartridge slot that is handed nothing
  still makes a cartridge node, whose ROM was never allocated - so the boot
  believed a cartridge was in. Spec.portLeftEmpty leaves the 64DD's
  "Cartridge Slot" unopened, which is what makes it boot from the drive.
- The entry: machine N64DD, ares' "[Nintendo] Nintendo 64DD (NTSC-J)", the
  disk as the medium (mediumNode "Nintendo 64DD Disk"; .ndd, .d64, .n64dd),
  firmware n64ddIpl (the 4 MB IPL ROM). gen-machines leaves it out while
  tests/firmware/n64ddIpl is absent, and gen-config now skips a BIOS no built
  machine wants instead of stopping, so the package does not offer it yet.
- Measured: on a blank IPL ROM and a blank disk (zeros, nobody's) the machine
  builds and runs 60 frames, where it used to die before the first. Nothing
  more can be said without the real IPL: tests/local/N64DD's two tests say
  SKIP until then.
- Later the same day the owner's IPL ROM arrived: "64DD IPL (JPN)", id NDDJ
  (v1.2, SHA-1 BF861922...). ares gives it the drive's CIC 8303. With it in
  tests/firmware the 64DD is in the package (30 machines). With the drive
  empty the IPL starts, its boot code reaches the RSP's memory, it fills 164
  pages of RAM and settles to wait for a disk (black picture), the same
  picture a boot through Nintendo's PIF ROM shows at frame 200 - though that
  boot, in ares, never copies the IPL in at all (RAM all zeros), so it is no
  reference for the rest. The machine may start with no disk
  (bootsWithoutMedium), and two tests run it so: native == sandbox, and a
  savestate every frame changes nothing. A disk is still needed to see a
  game start.
- The file offered as a disk, "Doshin the Giant (Japan).n64", is not one: it
  is Zoinkity's cartridge conversion (CIC 5167, his name in the ROM, 65,090,560
  bytes, which is no disk format ares reads). As an N64 cartridge it stays on
  a black screen in ares, through the core's boot and through Nintendo's PIF
  ROM alike (the same digests), so that is ares and not this core.
- Then a real disk: SimCity 64 (Japan), a retail .ndd of 64,931,840 bytes
  (SHA-1 5D7D5046...). It boots through the IPL to the 64DD logo (frame 400)
  and the title screen (frame 2400), Start opens its menu, and Beginner mode
  plays into a city. The two disk tests run on it now.
- **The disk was not the same disk twice.** Native and sandbox agreed on the
  picture and the sound but not on RAM, and the native build did not even
  agree with itself from run to run. mia, converting a .ndd into the layout
  ares keeps (MAME's), stamps the disk's id with the host's clock and a
  random byte "to tell disk files apart when swapping"; the IPL copies the id
  into RAM. In the sandbox the clock is frozen, so there it was steady - but a
  movie would have been made on a disk that is not the dump. Patch 0029 leaves
  the id as it was dumped. Since then native and sandbox agree on every digest
  and native repeats itself.
- **A 64DD game saves on its disk**, so Export Save Data hands out the disk
  once a game has written to it (patch 0028 marks the write; a disk nobody
  wrote to exports nothing). It comes out whole, 70,627,520 bytes in MAME's
  layout, under the project's own file name, and a new project takes it as its
  game. ares holds the disk a 32-bit word at a time in the host's byte order,
  so the first export, handed out as it sat in memory, had every word's bytes
  reversed and stopped in the IPL; the export is now a copy in the file's
  order, made when asked and dropped at the next frame so that savestates do
  not carry it. Measured on SimCity 64: it first writes between 1,300 and 1,900
  frames into Beginner mode; the exported disk starts like the original; on it the
  game writes a segment sooner (it found its earlier save); and the same
  inputs on it export a byte-identical disk. A test does exactly that, and
  was seen to fail on the reversed export.

One real fix came out of it and stayed: `g_isN64` asked which ID this was, so it
caught the Nintendo 64 and would have missed every other machine ares builds
through `Nintendo64::load`. angrylion's output pointer then stayed null and the
first frame took the process with it. It asks which MACHINE now.

## A cartridge's save data went out backwards and never came back in (2026-10-15)

The owner asked for a check of the Nintendo 64's save data after the 64DD's
disk turned out to be held with each 4-byte word reversed. Both suspicions
held, on Super Mario 64 (its EEPROM):

- **Export Save Data handed out the chip as it sits in memory.** ares keeps
  every Nintendo 64 memory - EEPROM, SRAM, Flash and the 64DD's disk - a
  32-bit word at a time in the host's byte order, so each word's bytes were
  reversed against the file ares itself writes. Super Mario 64 tags its save
  files "DA" and its menu "HI"; the export read "AD" and "IH". Now every
  export is a copy in the file's order (the same helper as the 64DD's disk).
- **The Save data slot was never read.** mia looks for a save file named
  after the game (`<game>.eeprom`) beside it, and the core never handed it the
  project's file: with a save in the slot the EEPROM still started blank, all
  0xff. Now the core puts the slot's file into the chip mia made for the
  cartridge before the cartridge is plugged in. The file must be the chip's
  size; any other size is refused with both sizes named, rather than cut.
- Measured: Super Mario 64, Start at the Mario head, the sound setting changed
  from STEREO to MONO on the file select (the game writes its EEPROM then).
  The export has the tags where the game puts them and sound mode 1; a new run
  with it in the slot shows MONO on the file select, the same in both builds.
- Tests: two that need nothing licensed (the hello-world ROM with a homebrew
  header asking for a 512-byte EEPROM: a save goes in and exports as it came;
  a 511-byte save is refused and says why) and two on Super Mario 64 in
  tests/local/N64 (SKIP without it). Seen to fail with the export in memory
  order (three of the four) and with the slot ignored (three of the four).

## A tape deck is not a cartridge slot

Every MSX has both, and the adapter used to hand whatever medium the project
named to every port that takes one. Given a cartridge, ares' tape reads the rate
it is meant to play at, gets nothing, and divides by it: **an MSX with a
cartridge in it killed the process before the first frame, in the shipped
core**. Only a machine with no medium at all had ever been put through the gate
- the "MSX BASIC" leg - and that is the one case where nothing is handed over.

A tape pak says it is one by carrying the rate it plays at, so a deck is handed
a medium only when the medium is a tape and otherwise nothing, which ares reads
as an empty deck. Cassettes and the .wav and .tzx forms of them load and the
gate now runs an MSX with a cartridge in it, which is the path that was broken.

## A keyboard is declared the way it is printed (chimera#232)

The ZX Spectrum's forty keys were declared wrongly three ways at once.

**Two of them did not exist.** ares lists the keys in one array, and a comma
that fell inside a string - `"C," "V"` - makes one key named `C,V` of two. The
row came up one short, so C and V could not be pressed at all and the matrix
read the next row's keys in their place. Patch 0026 moves the comma; it is an
upstream typo and nothing else.

**The order was the matrix's.** CAPS SHIFT, A, Q, 1, 0, P, ENTER, SPACE, then
Z, S, W, 2: the order the machine scans, and so the order of the controller
window and of every TAStudio column. `KEY_ORDER` in `gen-config.py` lists a
keyboard top row first, left to right; a key it does not name keeps ares'
place after the ones it does, so a list that falls behind upstream loses
nothing.

**Seven keys were bound, to a gamepad.** The defaults went by the name of the
leaf - a key called A took the pad's A, a key called 1 took the pad's X.
`KEYBOARD_KEYS` binds a keyboard machine's keys to the host's own: letters and
digits to themselves, ENTER and SPACE to theirs, CAPS SHIFT to Shift and SYMBOL
SHIFT to Ctrl.

The mnemonics changed with it - each key is its own character, `<` ENTER, `^`
CAPS SHIFT, `$` SYMBOL SHIFT, `_` SPACE, and the deck's `>` and `#` - so a
Spectrum movie made before this build belongs to the package it was made with,
which its project pins. No other machine's columns moved.

**A column is headed by what is printed on the key (chimera#225).** One
character does not tell a keyboard's keys apart - an MSX had five whose letter
was F and nine whose letter was K - and the movie's text cannot spend more.
Chimera now takes a `"headers"` declaration beside the mnemonics, which heads
a button's column in TAStudio and is never written into a movie, and
`BUTTON_HEADERS` gives one to every key a letter does not name: CAPS, SYMB,
ENTER and SPACE on the Spectrum; SHIFT, CTRL, GRAPH, F1 to F5, the arrows, the
numeric pad as N0 to N9 and the rest on an MSX; TPLAY and TSTOP on the deck.
The generator stops if two columns of a machine would be headed alike.

What proves it is the Spectrum's own ROM. At the prompt the keyboard routine
leaves the last key's code in LAST_K (0x5C08) and, in K mode, a letter is its
capital's ASCII plus 0xA5. The gate presses each of 38 keys alone on a fresh
machine, in both flavours, and reads that byte: C gives 0xE8 (CONT), V gives
0xFB (CLS). With upstream's comma put back the leg fails on exactly C and V.

## A BIOS that is not one file

Every BIOS up to here was one dump, pinned by hash, and that is right: the
package should pin what was verified rather than what somebody hoped would work.
Two of these machines break it.

A **Mega CD BIOS is region specific** and a disc will not boot on the wrong one.
A **PC Engine CD's System Card** decides what a disc can do at all: a Super
CD-ROM2 game wants System Card 3.0 in its own region, an early CD-ROM2 game runs
on any of them, and a Games Express disc wants the Games Express card. Pinning
one hash apiece would have shipped a Sega CD that only runs American discs and a
TurboDuo that only runs Japanese ones.

Chimera's decision language already has the shape, and its own test says so:
variants of one id are separate entries with disjoint conditions, and a sync
setting picks between them. So each variant is declared and hashed separately,
one setting (`mcd.bios`, `pcecd.card`) chooses, and the guest opens the id and
never learns which file it got. A movie records the setting, which is exactly
what a movie should record.

Each variant's file is the developer's own copy at
`tests/firmware/<id>.<value>`; a variant with no file there is not declared, so
whoever builds the package ships the regions they own. One variant alone needs
no setting to choose it and is declared plainly.

**And a bug the same work found.** Firmware was declared once per id, with
`requiredWhen` naming the FIRST machine that asked for it - so a Mega CD 32X,
whose four BIOS files had all been declared for the Mega CD and the 32X, asked
for none of them and would have failed to load with nothing to say. The
condition names every machine that wants the file now.

## Firmware

Four machines need a console BIOS - the Game Boy Advance, the ColecoVision, the
MSX and the PlayStation - and none of it is in this repository.

The package declares each one - id, size, SHA-1, a suggested filename and the
condition it is needed under (`{"setting": "machine", "is": "gba"}`) - and
Chimera resolves it, remembers where the user keeps it, and mounts it in the
guest under that id. So the guest opens `fopen("gbaBios")` and never sees a
path, which is the same rule everything else in a core follows.

The hash is not chosen: `gen-config.py` takes it from the file under
`tests/firmware/` that `gen-machines` actually built the machine with. The
package therefore pins the BIOS that was *verified to work*, rather than one
somebody believed would. `tests/firmware/` is gitignored, and the gate skips the
legs whose BIOS is missing and says which - so a CI runner with none of them
still checks the other thirteen machines and reports honestly that it did.

The one machine that could stop needing this is the **MSX**: C-BIOS is an
open-source MSX BIOS, and if ares runs cartridges with it then the MSX could
move to the group that needs nothing. Untested.

## The analogue stick

Worth its own section, because it is a decision about what a movie *means*.

Modern ares takes stick input in the **±32767** range of a PC gamepad and puts
it through a deadzone, a response curve and the octagonal gate a real stick is
physically held in before the machine sees it. That is right for somebody
playing with a thumbstick. It is wrong for a movie, and it hid a bug: passing
the console's own signed byte landed *inside the deadzone*, so the stick did
nothing whatsoever - found by an input leg that watched three stick positions
produce one machine.

A Nintendo 64 tool-assisted run is written in **the byte the controller
reports**. That is what mupen and BizHawk record, what every existing N64 movie
contains, and what a frame of one means: not "the player pushed the stick about
this far" but "the game read exactly this number". So `patches/ares/0008` takes
the shaping out and the axes pass straight through - the frontend hands over the
signed byte and the machine reads it back unchanged. The declared range is the
byte itself, -128..127, positive up and right.

Two consequences worth stating. Everything in the byte range is now reachable,
including the small values that the deadzone used to swallow whole. And a run
recorded here means the same thing as a run recorded in mupen, which is the
point of choosing this convention over the physically faithful one.

The gate checks it directly rather than by digest: seven stick positions, each
compared against what the controller actually reported to the machine.

## In the frontend

The package is not finished when the gate is green - the gate loads the guest
directly, and Chimera loads it through a project, a core manager, an input
system and an encoder. So the whole of that was walked once, headless: a
hand-written `.chimeraProject` naming the package and a Game Boy ROM, opened
headless in Chimera's window (the gate has it record with Encode Video from a
script), and the result read back with
`ffprobe`.

It works, and it found one thing that no digest could have.

### The refresh rate was wrong on every machine but one

The core reported **60Hz** (or 50 in PAL), because that is what the two lines it
had said. No machine here actually runs at 60Hz. A Game Boy is
4194304/(456*154) = **59.7275Hz**; a Famicom is 60.0985; a Mega Drive is
59.9228. Half a percent - which is a video file whose audio drifts a second out
over half an hour, and a movie whose length in seconds is wrong by the same
amount.

ares already knows the true figure and offers it: every machine calls
`Platform::refreshRateHint` with a rate it computed from its own master clock.
The core now keeps that number, and `vsyncNumerator`/`vsyncDenominator` recover
the ratio it came from with a **continued fraction** rather than approximating
it - a rate that arrived as a double goes back out as 262144/4389, exactly the
integers the machine divided. A machine that never hints keeps the nominal rate
for its region, which is what the Nintendo 64 gets (ares hints a flat 60 there
itself).

| | reported before | reported now |
| --- | --- | --- |
| Game Boy, Game Boy Advance | 60/1 | 262144/4389 = 59.7275Hz |
| Famicom | 60/1 | 311851/5189 = 60.0985Hz |
| Mega Drive, Master System | 60/1 | 183843/3068 = 59.9228Hz |
| WonderSwan | 60/1 | 4000/53 = 75.4717Hz |
| Atari 2600 | 60/1 | 27325/456 = 59.9232Hz |
| Nintendo 64 | 60/1 | 60/1 |

The seeds of the continued fraction are worth one line, because getting them
wrong does not look like an error: `h(-1)=1, h(-2)=0` and `k(-1)=0, k(-2)=1`.
With `k(-1)` set to 1 instead the first version reported 0.98Hz, which is
nonsense the code was perfectly happy with.

### The two machines that cannot say in time

The rate above comes from ares, and almost every machine hands it over while it
is being built. Two do not: the **Atari 2600** and the **WonderSwan** work their
rate out from the frame they have just drawn, because on those machines the
number of lines in a frame is something the *program* chooses. They say nothing
at all until a frame has gone by - and the frontend asks once, at load, and
writes the answer into the movie.

The cost of getting it wrong is not small. A WonderSwan runs at **75.4717Hz**;
reported as 60 it is a quarter out, which in a recording is Chimera's
audio-driven writer dropping a fifth of the frames on the floor - a hundred and
nineteen frames written of a hundred and fifty asked for, measured.

**Running the machine to hear the answer and putting it back was tried, and it
does not work.** Two ways:

- `power()` twice is not the same machine as `power()` once. The two machines
  this would apply to were the only two of fifteen whose digests moved, which is
  how it was caught.
- Restoring a savestate over a machine that has only just powered on does not
  give the machine back either - `serialize` synchronises the threads and
  power-on has not, so what comes back is a machine that has been synchronised.
  Taking the state alone changes nothing (checked); it is the restore that
  lands somewhere else.

  Worth stating plainly, because it sounds worse than it is: **during a run the
  round trip is exact**. A WonderSwan saved and reloaded before every one of 120
  frames is byte-identical to one that was left alone. It is only the untouched
  power-on state that a savestate cannot reproduce.

So the two rates are **declared** in `waterbox/machines.h`, as the rationals
ares' own constants divide out to - `3579575/(228*262)` and `3072000/(256*159)`
- and the declaration is checked rather than trusted. `run-native
--report-refresh` prints what the table declares beside what the machine says
once it has been running, and they have to agree exactly:

```
  A26  refresh declared 27325/456 observed 27325/456
  WSC  refresh declared 4000/53   observed 4000/53
```

The gate runs that check on every machine it has content for. It cannot run it
on these two, because it has no Atari 2600 or WonderSwan ROM it may carry - so
those two lines above are the record of it, taken by hand against a commercial
cartridge, and they are what to re-run if the numbers are ever doubted.

### Four faults the Game Boy could not have found

A Game Boy has no controller port, one audio stream, stereo sound and a small
cartridge. It is the one machine in the core that misses every one of these, and
it was the machine the frontend had been walked with. A Famicom and a Mega Drive
found all four in an afternoon.

**Audio streams were concatenated rather than mixed.** A machine with more than
one voice - a Mega Drive has the YM2612 and the PSG - had each stream's samples
appended to the frame in turn, so a Mega Drive frame came out twice as long as
it should and the frontend played PSG followed by FM at double speed. 1470
samples a frame where the refresh rate wants 736. A sample is now taken from
every stream and summed, and only when all of them have one waiting, which is
ares' own rule in `desktop-ui/program/platform.cpp`. 735 a frame now.

**Monaural streams left the right channel uninitialised.** `Stream::read` writes
only as many channels as the stream has, and the second slot of the buffer was
never zeroed - so ten of the twenty-one machines put whatever the stack held
into the right speaker. It is the mono signal in both channels now; an NES
encode through Chimera has left byte-identical to right.

**Every machine with a controller port refused to load.** The port settings were
the Nintendo 64's, spelt its way - `gamepad`, `mouse`, `controllerPak` - while
ares knows a Mega Drive's device as "Control Pad", a Neo Geo's as "Arcade
Stick", an Atari 5200's as "Controller", and `Port::allocate` is exact. That
did not show up until now because nothing had ever *sent* a port setting: the
gate writes `{"machine": ...}` and nothing else, so the core took its "nobody
said" path. A project is not like that - Chimera gives every declared setting a
value - so every ported machine got `gamepad` and answered *this machine has no
such device for that port*.

The id is matched to the machine's own name on letters alone now (case ignored,
spaces dropped), and the ports take `default`, which is what the package ships
and the only answer that means the same thing on all twenty-one.

**The wizard would offer no cartridge but a Nintendo 64's.**
`file_slots.json` still declared `.n64/.v64/.z64` alone. Chimera narrows a slot
by the chosen machine's own extensions, so what belongs in the slot is the union
of all of them - which is generated from the machines now rather than typed.

### What let them hide, and what was done about it

The gate could not have caught any of these, and one thing made it worse: **the
gate's runner sandboxed the guest in a different arena from the one the package
asks for** - 384 MB of mmap where `waterbox.config` says 256 - under a comment
claiming the two matched. So `waterbox/memory-layout.h` is generated from the
package and included by `run-wbx.cpp`, and `gen-config.py --check` fails if
anybody edits one without the other. `file_slots.json`'s formats are generated
the same way.

sbrk went from 16 MB to 32 MB while this was being looked at. The Famicom wants
more than 16 while mia works out what board a cartridge has; musl asked, miniBox
said no, and musl went to mmap and carried on - so it cost nothing but a page of
`sbrk heap exhausted` on stderr, and stayed invisible until a machine other than
the Game Boy went through the frontend. Raising it is free: a savestate holds
the pages that were touched, not the ones that were offered.

### The leg that would have caught them

`waterbox/run-frontend-gate.sh` is the gate run-gate.sh cannot be. It builds a
real `.chimeraProject` from the package's own `waterbox.config` - **a value for
every declared setting, not just the machine**, which is exactly how the ports
came to be handed a Nintendo 64 device name on a Mega Drive - opens it headless,
records it to a video file, and reads the file back with `ffprobe`. What it
compares is what the *core* says against what *Chimera wrote*: the refresh rate,
the picture size, 44100 stereo sound, and no `sbrk heap exhausted` anywhere in
the log.

It is separate from `run-gate.sh` because it needs a built Chimera with its
window, ffprobe and ffmpeg. It skips, loudly, when they are missing, so it stays
a developer's leg rather than a public runner's:

```
CHIMERA_ROOT=/path/to/chimera ./waterbox/run-frontend-gate.sh
```

It was checked against the fault it exists for rather than assumed to work:
pointing the package's `port1` default at a Mega Drive device made the Nintendo 64
leg fail with the exact message the four faults began with - *ares: this machine
has no such device for that port* - and putting it back made it pass.

Three legs, and one honest skip. **A PlayStation with no disc cannot be made
into a project at all**: the core boots one (it is the gate's PS1 leg) but
`file_slots.json` declares the cartridge slot `min: 1`, and it is one slot shared
by twenty-one machines, so loosening it would let somebody make a Famicom project
with no cartridge in it. A BIOS shell is not something anybody records, and the
gate already compares that machine both ways, so the skip is the right answer
rather than a thing to fix.

What it still cannot see: the audio faults above. Every machine the gate has
free content for is stereo with a single stream, so neither the mixing nor the
monaural channel would have shown up. That wants a free Mega Drive or Famicom
ROM more than it wants more code.


## Windows, and the sandbox bug it found

Everything above was measured on Linux. **On Windows the core used to load and
then die on its first frame**, on every machine, and it always had - the commit
before any of this work (`40e1559`) crashed identically, so nothing here caused
it. It was a miniBox bug, it is fixed (miniBox `9f1c533`), and this core needs
that version or newer. What follows is how it was found, because the way it
died left nothing to read.

What is known, all of it by experiment:

- The core **loads**. A zero-frame run reports `frames=0` and exits cleanly:
  machine setup, mia, the cartridge and the console BIOSes are all fine.
- It dies on the **first frame**. `--frames 1` fails exactly as `--frames 120`.
- `0xC0000005`, an access violation. Run through WSL it looks like exit code
  **5**, which is the low byte and thoroughly misleading; a `.cmd` file's
  `ERRORLEVEL` gives the real number.
- **miniBox writes no diagnostic**, which is itself the clue.

The Windows Event Log gives a faulting RIP whose module is "unknown". It is in
the guest: the guest's base is `0x36f00000000`, so `nm -n core.wbx` resolves it
to **`co_entrypoint` in libco.c, at its first instruction** - `push %rax`. A
push faults only when **`%rsp` is invalid**, so the cothread switch is arriving
on a stack the Windows host will not let the guest write. And a bad `%rsp` is
also why nothing is logged: Windows cannot dispatch an exception handler onto a
broken stack, so the VEH that would have explained it never runs.

Ruled out, by trying them rather than by arguing:

| tried | result |
| --- | --- |
| cothread stacks 128KB -> 2MB (`Thread::Size`) | no change |
| `MB_STACK_GUARD=0` | no change |
| the arena being too big (312MB) | rpcs3 asks for 42GB and works |
| the host being broken generally | quickernes runs 120 frames, exits 0 |

So it reads as a **miniBox bug on the Windows host**, not an ares bug - and
ares is the only core here that switches stacks, which is why it is the only
one that shows it. Fixing it touches a component every Chimera core shares.

To reproduce without a frontend: cross-build `chimera-run.exe` from Chimera's
`build/meson-windows`, put the `*.dll` beside it, and run the package with a
movie - driven from a `.cmd` file, so the exit code survives.
`waterbox/tests/make-project.py` writes the project, and its `input` field is
the movie log.

### What it turned out to be

Windows delivers an exception by pushing a context record onto the faulting
thread's **own stack**. miniBox protects a clean writable page read-only so that
its first write faults - that is how dirty tracking works - and when that page
is the one the stack pointer is in, the kernel's own write fails too. There is
nowhere to deliver to, so the process is terminated outright: no handler, no
diagnostic, an access violation for an exit code.

ares walks into this every time. libco takes each component's coroutine stack
from `malloc`, so they are ordinary read-write pages rather than anything the
sandbox knows is a stack; sealing marks them clean; and the first `push` after
that is a write fault on the page the stack pointer is in. Linux never showed it
because the handler there runs on a `sigaltstack`.

The fix (miniBox `9f1c533`) makes a clean writable page a **guard page** on
Windows instead of a read-only one. The kernel clears the guard bit *before* it
raises, so the page is writable by the time the context record lands on it; the
first touch still traps, which is all dirty tracking wanted. miniBox's own
`test_write_with_sp_in_a_clean_page` reproduces it in five lines of assembly and
dies with `0xC0000005` without the change.

Measured after: ares runs on Windows and its picture is **byte-identical to the
Linux run**, with saving and reloading before every frame changing nothing.
quickernes, gpgx and stella are unaffected and still byte-identical across the
two hosts.

One thing that is *not* fixed and is nothing to do with this: Chimera's Windows
recorder writes **640x480** whatever the machine drew, where the Linux one
writes the machine's own size. quickernes does it too, so it is the frontend's,
and it is somebody's next bug rather than this core's.

## A PlayStation disc needs an arena, not a cartridge's

mia holds the whole medium in memory while it loads it. That is fine for a
64MB Nintendo 64 cartridge and it is not fine for a **622MB PlayStation disc**:
the guest asked for memory the 256MB mmap arena did not have, musl's allocator
gave up, and the guest called `abort()` - which reaches the host as
`unimplemented syscall 200`, because `tkill` is how musl raises a signal and the
sandbox has no signals. From outside, the machine simply died on its first frame
advance.

It looked like a Windows fault and it is not: it reproduces exactly the same way
on Linux, in `run-wbx`, with no frontend anywhere near it.

Measured rather than guessed: that 622MB image fails at 512MB and at 768MB, and
runs at 1024MB - about one and a half times the image, which is the copies mia
and ares hold between them while loading. The arena is **2048MB** now, which
covers the largest CD anybody will hand it.

It costs address space and very little else. **The disc pages are never
written**, so they never become dirty, and a PlayStation savestate with a disc
loaded is 5.3MB. Streaming the medium instead of holding it is the real fix and
nobody has written it.


## The machine's own settings

ares gives each of its machines settings of its own - a Game Boy's DMG
revision, a WonderSwan's headphones, whether the boot ROM is skipped - and this
core used to offer none of them. They are not decoration: **each one changes
what the machine does or what it draws**, so each one is something a movie has
to pin, which means the package has to declare it.

They are taken from ares rather than typed. `gen-machines` walks each machine's
node graph for `Node::Setting` the same way it already walks it for inputs, and
`gen-config.py` turns that into three things: the package's declaration, the
guest's key-to-node table in `machines.inc`, and the gate's check that the two
still match. **Thirty-eight** of them across eleven machines, and adding a
machine that has more costs a regenerate.

Every ares setting type reads and writes through one string-shaped interface on
its base - `readValue`, `readAllowedValues`, `writeValue` - so the value travels
as text and the machine converts it. Nothing in this core knows what any
individual setting means.

### They are scoped to the machine

A package's settings are one flat list, and twenty-one machines' worth at once
is a list nobody can read and a set of choices most of which do nothing. So a
declaration now says which machine it belongs to (`when`, the same shape the
machines already use), and Chimera shows a machine only its own. The three the
core wrote itself that were always the Nintendo 64's - the real-time clock, the
video interface, the deinterlacer - say so now too, and `region` is offered only
on the nine machines that have a PAL form.

Keys are machine-scoped for the same reason: `gb.version` is a DMG revision and
`gbc.version` is a CGB one, same word and different lists, and a movie records
the value forever.

### One that resolves to nothing

`find<Node::Setting::Setting>(path)` matches a node's **exact** identity, and
Setting is the base - a Boolean answers to `setting.boolean` and never to
`setting` - so asking for the base finds nothing at all and every setting
silently did nothing. Each concrete kind is asked in turn instead.

### What was measured

`gb.fastBoot` and `gb.colorEmulation` change the machine and the picture
respectively, in both flavours identically. `interframeBlending` was measured on
moving content and **changes nothing this core hands over**; it is declared
because ares declares it, and it is worth knowing it is inert here.


## The region is suggested from the game (2026-11-02, chimera#447)

The region setting starts at NTSC, and a European game on an NTSC console can
stay black: Rogue Squadron (Europe) (Rev A) did, at frames 700, 1350 and 1500,
and on a PAL console shows its language screen. So the package declares
`"suggestSettings": true`, and `SuggestSettings` (waterbox.cpp) reads the game
with ares' own media reader, the same reading the machine is built from, and
suggests the region it names: `pal` for a game made for PAL consoles, `ntsc`
for one made for NTSC consoles, nothing for a game made for both (mia's
"NTSC,PAL,MPAL" for a Nintendo 64 cartridge whose country is 0, and the lists
it gives a Mega Drive cartridge that names several) or for a machine with one
form only. New Project puts the value in and says where it came from
(`suggest.region`). It is a suggestion: the person can still choose.

The frontend gate asks it of the test cartridge three ways: as it is (made for
every region: nothing suggested), with its country letter made "E" (NTSC) and
made "P" (PAL). With PAL not read, two of the three failed.

## The Neo Geo booted into its controller test

Reported as a DIP switch, and it was not one - but the reporter was right that
it was a switch-shaped problem, and looking for the switch is what found it.

**An unconnected controller port read as every button held down.** The Neo Geo's
controller lines are active low - an Arcade Stick returns `~data` - so an empty
port with pull-ups reads all ones. ares returned zero, which told the machine
that all eight buttons and both controls on that pad were pressed, and the BIOS,
seeing an impossible pad, went into its controller test instead of booting the
game. It is visible in the test screen itself: the P2 column reads 1 on every
row.

Fixed where it was wrong: an empty port answers `0xff` and `3`. A Neo Geo with
one controller in port 1 now boots the game, and its digests are **identical** to
one with both ports filled - which is the right answer, because an empty port
and an idle one are the same thing to the machine.

### The DIP switches, since they were asked about

`REG_DIPSW` was eight hardcoded ones in ares, one of which is "settings mode".
They are settings now - Settings Mode, Two Coin Chutes, Normal Controller,
Multiplayer, Free Play, Freeze and a Communication ID - defaulting to what plays
a game rather than to what ares had.

They change nothing on the machine that was reported, and that is worth writing
down: **`REG_DIPSW` is an MVS register**, and the BIOS here is an AES one, which
never reads it. Traced, not assumed - a counter on the read showed it is not
touched in six hundred frames. They are exposed because they are real hardware
switches that ares was answering for nobody, and they will matter the day an MVS
BIOS is used.

## Not done

In rough order of what would matter first:

- **Speed on the Nintendo 64** - measured, and it is the real problem. See
  below.
- **Two machines that have never run anything** - the MSX and the MyVision,
  for want of a ROM. Everything else has booted something; fifteen have booted a
  commercial game.
- **A commercial game in the gate.** Fifteen machines were compared against real
  cartridges by hand, native against sandbox, and agreed - but none of that is
  in `run-gate.sh`, because the ROMs cannot be committed. The gate's own legs
  are homebrew. What that leaves untested on a schedule: save chips, the 64DD,
  the Transfer Pak and the Expansion Pak.
- **`n64-systemtest`** (MIT) is the accuracy suite ares itself is tested against
  and would be a far stronger gate than three homebrew ROMs. It needs a Rust
  MIPS toolchain to build, which is why it is not here yet.
- **Save data beyond the Nintendo 64.** Every other machine's saves live inside
  the savestate and cannot be exported, because mia writes them through a host
  path this core does not give it.
- **Publishing**: no `chimera.yml`, no row in Chimera's `official-cores.json`,
  no release, and the repository is not pushed anywhere. The package builds,
  passes Chimera's contract tests and has been run end to end by the frontend -
  but publishing it is Sergio's to authorise and has not been.
- **Optional tooling**: no registers, no trace, no core-rendered surfaces.
  Memory domains, buses and the Nintendo 64's save-data export are done.
- **A free Mega Drive or Famicom ROM.** `run-frontend-gate.sh` exists now, but
  every machine it can run is stereo with one audio stream - so the two audio
  faults above would still have got past it. One redistributable multi-voice or
  monaural ROM in `tests/content/` closes that, and nothing else does.

## Speed

Measured on this machine (20 cores, but the emulation is one thread), 600 frames
per figure, native and sandboxed:

| machine | native | sandbox | against real time |
| --- | --- | --- | --- |
| Nintendo 64 | 59 fps | 69 fps | **about 1x** |
| Game Boy | 318 fps | 320 fps | 5.3x |
| PlayStation | 276 fps | 275 fps | 4.6x |
| Game Boy Advance | 228 fps | 221 fps | 3.8x |

Three of the four have room to work in. **The Nintendo 64 has none**: it runs at
roughly real time on a homebrew ROM that barely draws, which means a real game
will not reach it, and a tool-assisted run wants to go much faster than real
time, not slower.

Two things are worth knowing about that number. The sandbox is not the problem -
it is as fast as the reference, and on the N64 slightly faster. And **the
renderer is not the problem either**: running with drawing off is not faster
(53 fps against 59), so the cost is the CPU and RSP interpreters and the
machine's own stepping, not angrylion.

So the answer was the recompilers, and since 2026-10-19 they are the default
(see "The recompilers" above): Super Mario 64 runs at about 118 frames a second
in the sandbox, against 43 with the interpreter.

### The SSE4.1 question, measured and deliberately declined

ares has two implementations of the Nintendo 64's RSP vector unit: a SIMD one
that needs SSE4.1, and a scalar fallback. Without `-msse4.1` the fallback is
what compiles - which is neither what ares normally runs nor what BizHawk's port
runs, and PCSX2's core already asks SSE4.1 of a machine, so the floor would not
be new to Chimera.

It was tried. It bought **no speed at all** on the content here, and it
**changed the audio** - video and memory identical, audio and machine state
different. So the two implementations do not agree, ares treats the scalar one
as the accurate path (its Reference profile forces it), and there was nothing to
buy with that difference. The flag is off, with a comment in `meson.build` saying
why. Somebody measuring a game that actually leans on the RSP should revisit it.

## The Neo Geo Pocket presses its own power button

The rerecord suite - play to X, go back, edit, replay - failed every point on
the Neo Geo Pocket Color and nowhere else. Twelve kilobytes of CPU RAM diverged,
starting on the FIRST frame after the machine was put back, and only through
Chimera; the gate's own save-and-reload leg was clean.

The cause is a node that is both an input and machine state. `CPU::main()`, when
the machine halts inside the BIOS, presses the power button on the user's
behalf - `system.controls.power->setValue(true)` - so that a Neo Geo Pocket boots
without anybody holding a switch, and `CPU::pollPowerButton()` then drives the
NMI line from that same node. ares writes it; the frontend also writes it.

A frontend pushes a button only when it CHANGES. Chimera keeps a record of what
the guest was last told and crosses the boundary only when it moves, because
four controllers of buttons every frame is not free. Two consequences meet here:
a button that starts released and is never pressed is never pushed AT ALL, and
after loading a state every button is pushed again, because the state rewrote
whatever the guest believed was held and the record cannot be trusted. So the
first push the power button ever received was the resend after a state load -
"not held" - landing on top of ares' own press and asserting the NMI.

**The change detection moved into the adapter**, below the boundary, where it is
guest memory and travels in the savestate (`g_buttonPushed` in machine.cpp). A
push that says what the last push said is dropped, whatever the machine has done
to the node since; a push that says something new goes through. After a state
load the record holds what it held at that frame, so the frontend's resend is
exactly the no-op it should be. It starts at what the nodes hold when they are
bound - released, every one - rather than at "nothing yet", which is the half
that makes the power button's first resend a no-op too.

Nothing else changes for any other machine: ares writes no other button node, so
the record always matches the node and every push goes through as before.

**Why the gate could not see it.** Its rerecord leg pushes every button every
frame, so a resend is nothing new; and it saves and reloads the SAME frame, so
state a savestate leaves out still holds the right value. Both blind spots are
now legs of their own:

- `--set-on-change` makes the runner push a button only when it moves, and
  forget its record after a state load, which is exactly Chimera's discipline.
  A machine told the same thing twice must not notice.
- `--rewind-at F` saves at F, runs a frame, puts the save back, and lets the
  loop run that frame again - going back to a frame the machine has LEFT, which
  is what a seek does and what the old leg never did.

Both run for every machine in the gate. The Neo Geo Pocket needs a cartridge to
boot at all, and the only ones that exist are somebody's property, so its legs
read from `tests/local/<machine>/` - gitignored, exactly as `tests/firmware/`
is - and are skipped where that is empty. With a cartridge there they fail
without the fix and pass with it.

## Numbers, as of the twenty-one-machine build

- `core.wbx` is 20.2 MB with every machine in it - it was 9.3 MB with only the
  Nintendo 64, so twenty more machines cost about eleven megabytes between them. The
  package is built reproducibly (the build script packs twice and compares).
- The declared arena is 296 MB, and **mmap is the part that matters**: a 1 MB
  cartridge already needs more than 80 MB there, because the ROM is held three
  times while loading - mia's vector, the pak's copy, and ares' own
  `Memory::Writable`. 256 MB leaves room for the 64 MB carts. Collapsing those
  three copies is the obvious saving and has not been attempted.
- The Nintendo 64's boot ROM took about **90 frames** to hand over to the
  cartridge, and any test shorter than that was testing the PIF rather than the
  game - which cost an hour the first time, when a 30-frame run drew a black
  screen and looked like a broken renderer. The HLE boot hands over on frame
  zero, so this is now a trap only for anyone comparing against a real boot.

## 2026-10-14: the default bindings name keys Chimera sends

P1 Gamepad Z (the Nintendo 64 pad) was on LeftShift alone; it is on Shift and
LeftShift. Chimera hands a key to the bindings under one name: the name Chimera gives it ("Number1", "Enter", "Backtick",
"KeypadAdd") or else its own name ("Up"); and unless told otherwise it
reads the left and right Shift, Ctrl and Alt as one key each, "Shift", "Ctrl"
and "Alt". A default binding to
another name never fired, so those controls shipped unbound on the keyboard.
Checked on a virtual display: with 1, Return, left Shift and Up held, Chimera reports
Number1, Enter, Shift and Up. Left and right names stay beside the merged one,
for a setup with the merging off.

## 2026-11-20: a Game Boy Color boot ROM is a file anyone has

The Color's boot ROM could not be used with a real dump. `gbcBoot` was generated from ares' own copy, `mia/Firmware/Game Boy Color/boot.cgb-0.rom`, which is 2048 bytes with the 256-byte cartridge-header gap removed - the layout ares maps: `0x0000-0x00ff` and `0x0200-0x08ff` read into one 0x800-byte buffer (`ares/gb/cartridge/memory.cpp`). Every dump a person owns is 0x900 bytes; Rev 1 hashes `1293D68B...` and CGB-0 `DF5A0D2D...`. Chimera matches firmware by hash, so the declaration asked for a file nobody could supply. The Game Boy's entry was fine only because its ROM has no gap: the standard `dmg_boot.bin` hash equals ares' `boot.dmg-1.rom`.

Patch 0020 now trims a 0x900 dump to 0x800 before the system picks it up - drop bytes `0x0100-0x01ff` - and mounts a file that is already trimmed as it is. The declaration is generated from a real Rev 1 dump, so it pins 2304 bytes and `1293D68B...`; `tests/firmware/gbcBoot.known` lists CGB-0, which becomes the entry's `sha1s`. A Chimera build with the change (chimera-csx ee0f01a8, not yet released) accepts any hash in that list, and an older build ignores the key and still matches `sha1`, so the package stays readable by it. Trimming Rev 1 reproduces ares' own `boot.cgb-1.rom` byte for byte (`24DC297F...`) and CGB-0 reproduces `boot.cgb-0.rom` (`6F4115B7...`), which is what says the trim is the right one rather than merely a different one.

The gate had no Color leg, which is why none of this showed: `gbBoot` unlocked the Game Boy legs and `gbcBoot` was never booted. Five legs now run - compare with and without Start held, the memory tool, the savestate round trip, and input discipline - on the free `libbet.gb`, a Game Boy cartridge on a Color in compatibility mode, so they need no commercial content and skip without `tests/firmware/gbcBoot`.

Measured: the core gate is 45 passed, 0 failed with real dumps in `tests/firmware/` (`gbBoot` and `gbcBoot`). The five Game Boy Color legs pass - compare with and without Start held, the memory tool, the savestate round trip and input discipline - and the Game Boy legs pass unchanged, so the trim did not disturb the machine that has no gap. The trim itself is checked against ares' own files rather than by eye: trimming the Rev 1 dump gives `24DC297F...` and trimming CGB-0 gives `6F4115B7...`, exactly ares' `boot.cgb-1.rom` and `boot.cgb-0.rom`, which are the layouts `ares/gb/cartridge/memory.cpp` maps. The declaration now says 2304 bytes, `1293D68B...`, with `DF5A0D2D...` in `sha1s`.

Not proved here: the frontend gate, which needs Chimera's Qt window and was not built on this machine - the package through the window is CI's; and CGB-0 as the supplied file, since only Rev 1 was booted (the trim is the same code, and CGB-0's trimmed hash is the one ares itself carries).

## 2026-12-05: a Japanese Mega CD BIOS gets a Japanese console (chimera#725)

The Mega CD and the Mega CD 32X were built as a USA console, or a PAL one,
and never as a Japanese one: `machines.h` named `[Sega] Mega CD (NTSC-U)` and
`(PAL)` only. A Mega Drive tells a program which kind it is in bit 7 of its
version register (`ares/md/cpu/io.cpp`: 0 Japan, 1 export). A Japanese Mega
CD BIOS from v1.00O on reads that bit and, on an export console, stops at a
cyan screen: "ERROR! THIS IS AN NTSC-COMPATIBLE MEGA-CD FOR EXCLUSIVE USE IN
JAPAN AND SOUTHEAST ASIA". That included the BIOS the package pins for the
`japan` choice of Which Mega CD BIOS (v1.00S, `230EBFC4...`), so that choice
could not start anything. Found while testing the BIOS files for chimera#725;
the owner decided to fix it in the same batch (user-decided, 2026-12-04:
"Fix in this batch").

**The change.** A machine in `machines.h` may name a Japanese form and the
setting that picks it (`configNtscJ`, `ntscJSetting`, `ntscJValue`). The Mega
CD's is `[Sega] Mega CD (NTSC-J)` and the Mega CD 32X's `[Sega] Mega CD 32X
(NTSC-J)`, both in ares' own list of machines, picked when `mcd.bios` is
`japan` on an NTSC machine. A PAL machine stays PAL, and the USA and
European choices are the machines they were. The guest reads the setting
from the project's settings, as it reads the others; `run-native` takes it as
`--set mcd.bios=japan`. A project made before with `mcd.bios` at `japan` now
starts on a Japanese console. Before, it stopped at the error screen, so no
movie made on it could have played anything.

**Measured** on the native reference, with the USA disc Ecco the Dolphin in
the tray (no Japanese disc was at hand). On the Japanese console, at frame
900 every Japanese dump that was tried shows its own title screen: v1.00S,
v1.00P, v1.00O, v1.00L, v1.00G, v1.00C, v1.11, Rev A, Mega-CD 2 v2.00C, the
Aiwa CSD-GM1's v2.11C, the Asian v1.00S and both Wondermegas. After Start
each one but the Wondermega M2 reaches its CD player and reads the disc's 16
tracks; a USA disc does not start on a Japanese BIOS, as on the real
console. The Wondermega M2 shows "door open" and no disc, as the X'Eye (its
USA twin) does on the USA console. On the USA console v1.00S still stops at
the error screen, and a USA BIOS on the Japanese console stops at its own:
"THIS IS AN NTSC-COMPATIBLE SEGA-CD FOR USE IN NTSC REGIONS OTHER THAN JAPAN
AND SOUTHEAST ASIA".

**The gate** has two new legs, run with `tests/firmware/megaCdBios.japan`
and a disc in `tests/local/MCD/`: `a Japanese Mega CD BIOS shows its title on
a Japanese console and stops on an export one`, which counts the colours of
frame 900 (34 on the Japanese console, 2 on the export one, the cyan error
screen's), and `the Japanese Mega CD (native == sandbox)`. Each was broken on
purpose once: without the Japanese form the first fails (2 colours on both
consoles), and with the sandbox not told `mcd.bios` the second fails.
The whole gate: 75 passed, 0 failed, with every BIOS the package declares in
`tests/firmware/` and only the Mega CD disc in `tests/local/`, so the other
machines' local legs were skipped. Chimera's contract tests passed on the
package, and the frontend gate: 7 passed, 0 failed, 1 skipped (the
PlayStation's, which needs a project with a file).

Not proved: a Japanese game, since none was booted; the Mega CD 32X's
Japanese form, which was built but not run (no Mega CD 32X disc).

## 2026-12-05: the Mega CD BIOS takes any file and names its known dumps (chimera#725)

Each region's `megaCdBios` entry pinned one dump, and Chimera's New Project
took no other file. The USA one, `5A8C4B91...`, is the v2.00 that MAME calls
a verified dump, and few people have it: the "v2.00 (U) [!]" file that
collections pass around is `BD3EE0C8...`, a bad dump. Issue 725's reporter
had the USA v2.00W (`5ADB6C3A...`), a good dump that works in other
emulators and in ares, and New Project refused it.

The owner decided: "Accept custom BIOSes, still provide hash/names for known
ones", and in Chimera "Add acceptAny + names" (user-decided, 2026-12-04). So
each region's entry now says `"acceptAny": true`: any file of 131072 bytes
is taken, the project pins its hash, and a movie replays with the same file.
The known good dumps are named, so Chimera finds them by hash and says which
one it found: the pinned one by the entry's `label`, the others as
`{"sha1", "label"}` items of `sha1s`, from
`tests/firmware/megaCdBios.<region>.known` (`gen-config.py`,
`FIRMWARE_ACCEPT_ANY`). A name is a key of the package's tables, as every
firmware label is (`firmware.megacdbios.dump.sega_cd_2_usa_v2_00w`), and it
reads the same in all 26 of them, being a product's name. The three values of Which Mega CD BIOS, the hashes
they pin and the default are what they were, so a project made before finds
its file as it did. The core reads the BIOS as it is given
(`mia/system/mega-cd.cpp`), whatever its hash.

**The known dumps.** Each was checked against MAME (`mdconsole.cpp`, where a
few are kept with each 16-bit word's bytes swapped, so those were compared
swapped) and BizHawk (`FirmwareDatabase.cs`), and booted on the native
reference. "Boots" is a USA disc started (Ecco the Dolphin), "menu" is the
BIOS's own title screen and CD player with the disc read: a disc of another
region does not start, as on the real console, and no European or Japanese
disc was at hand.

| Region | SHA-1 | Name | References | On ares |
| --- | --- | --- | --- | --- |
| USA | `5A8C4B91D3034C1448AAC4B5DC9A6484FCE51636` | Sega CD 2 (USA) v2.00, pinned | MAME (verified), BizHawk | boots |
| USA | `F4F315ADCEF9B8FEB0364C21AB7F0EAF5457F3ED` | Sega CD (USA) v1.10 | MAME, BizHawk | boots |
| USA | `C5C24E6439A148B7F4C7EA269D09B7A23FE25075` | Sega CD (USA) v1.00 | BizHawk | boots |
| USA | `5ADB6C3AF218C60868E6B723EC47E36BBDF5E6F0` | Sega CD 2 (USA) v2.00W | MAME, BizHawk | boots |
| USA | `328A3228C29FBA244B9DB2055ADC1EC4F7A87E6B` | Sega CD 2 (USA) v2.11X | MAME, BizHawk | boots |
| USA | `2B125C0545AFA089B617F2558E686EA723BDC06E` | Genesis CDX (USA) v2.21X | MAME, BizHawk | boots |
| Europe | `7063192AE9F6B696C5B81BC8F0A9FE6F0C400E58` | Mega-CD 2 (Europe) v2.00, pinned | MAME (swapped), BizHawk | menu |
| Europe | `F891E0EA651E2232AF0C5C4CB46A0CAE2EE8F356` | Mega-CD (Europe) v1.00 | MAME, BizHawk | menu |
| Europe | `F5F60F03501908962446EE02FC27D98694DD157D` | Mega-CD 2 (Europe) v2.00W | MAME (swapped), BizHawk | menu |
| Europe | `9DE4EDA59F544DB2D5FD7E6514601F7B648D8EB4` | Mega-CD 2 (Europe) v2.11X | MAME (swapped); BizHawk calls it v2.21 | menu |
| Europe | `75548AC9AAA6E81224499F9A1403B2B42433F5B7` | Multi-Mega (Europe) v2.21X | MAME, BizHawk | menu |
| Japan | `230EBFC49DC9E15422089474BCC9FA040F2C57EB` | Mega-CD (Japan) v1.00S, pinned | MAME (swapped), BizHawk | menu |
| Japan | `4846F448160059A7DA0215A5DF12CA160F26DD69` | Mega-CD (Japan) v1.00P | MAME, BizHawk | menu |
| Japan | `9E1495E62B000E1E1C868C0F3B6982E1ABBB8A94` | Mega-CD (Japan) v1.00O | MAME (swapped), BizHawk | menu |
| Japan | `0D5485E67C3F033C41D677CC9936AFD6AD618D5F` | Mega-CD (Japan) v1.00L | MAME (swapped), BizHawk | menu |
| Japan | `6A40A5CEC00C3B49A4FD013505C5580BAA733A29` | Mega-CD (Japan) v1.00G | MAME (swapped), BizHawk | menu |
| Japan | `F30D109D1C2F7C9FEAF38600C65834261DB73D1F` | Mega-CD (Japan) v1.00C | MAME; BizHawk calls it Beta | menu |
| Japan | `204758D5A64C24E96E1A9FE6BD82E1878FEF7ADE` | Mega-CD (Japan) v1.11 | MAME, BizHawk | menu |
| Japan | `062E6A912E3683F7F127CBFD6314B44F93C42DB7` | Mega-CD (Japan) Rev A | BizHawk | menu |
| Japan | `D203CFE22C03AE479DD8CA33840CF8D9776EB3FF` | Mega-CD 2 (Japan) v2.00C | MAME (swapped), BizHawk | menu |
| Japan | `219D284DCF63CE366A4DC6D1FF767A0D2EEA283D` | Aiwa CSD-GM1 (Japan) v2.11C | MAME, BizHawk | menu |
| Japan | `3FC9358072F74BD24E3E297EA11B2BF15A7AF891` | Wondermega (Japan) v1.00W | MAME, BizHawk | menu |
| Japan | `E4193C6AE44C3CEA002707D2A88F1FBCCED664DE` | Mega-CD (Asia) v1.00S | MAME, BizHawk | menu |

The Japanese ones were run on the Japanese console that the commit before
this one added; on the export console most of them stop at the region error.

**Left out**, so Chimera takes them only as a file of the person's own:
the dumps BizHawk marks bad or hacked (`BD3EE0C8`, the "v2.00 (U) [!]"
above, whose title screen is broken on ares and which runs eleven times
slower there; `2F397218`, black; `27358448`, `0CCB6A35`, `830B4141`,
`523B3125` (often passed around as the European v2.00W), `0CBA6B33`,
`CFCF092E`, `45134EF8`, `73FC9C01`, `DC68146A`, `762D20EB`, and `2BD871E5`,
which is 131074 bytes); the JVC X'Eye's (`651F14D5`) and the Wondermega M2's
(`B3F32E40`), which on ares never see the disc ("door open"); and the
LaserActive's, which is another machine and stops at its own menu.

**Tested.** The core gate: 76 passed, 0 failed, with every BIOS the package
declares and the USA disc (the other machines' local legs skipped, no
content). Its new leg, `every region's Mega CD BIOS takes any file and names
its known dumps`, reads the committed declaration, so it runs on CI too; it
was broken on purpose three ways and failed each time (a region without
`acceptAny`, a bad dump named, a pinned hash moved). Chimera's contract
tests passed on the package, both from a Chimera with `acceptAny` (which also
checks the names are keys and the hashes well formed) and from one without
it (a0b446f8). The frontend gate: 7 passed, 0 failed, 1 skipped.

Through Chimera's own New Project and Firmware window view models, with this
package (a check written for it, not part of either repository): the
reporter's dump, renamed, is found by its hash and named ("found: a renamed
bios.bin (Sega CD 2 (USA) v2.00W)"); `BD3EE0C8`, a 128 KiB file the package
does not name, is taken as the person's own, with the line that says so; a
131074-byte file is refused ("is 131074 bytes, and this firmware is 131072
bytes"); and the Firmware window names the known dump it finds.

On a Chimera without `acceptAny` the package behaves as the one before it:
the key is ignored, a named item of `sha1s` is skipped, and each region takes
only the dump it pins.

Not proved: a European or a Japanese game, since none was booted; a project
made and replayed with a file of the person's own through the window (the
view models were driven, the window was not).

## 2026-12-11: the picture handed out is in no state (Chimera's turbo states check)

Chimera's Turbo seek runs frames without drawing them
(`SetRenderingEnabled(0)`) and stores states on the way. The picture handed
out (`g_video`), its size (`g_videoWidth`, `g_videoHeight`) and the drawing
switch (`g_rendering`) were in memory a state holds, so a state stored on
such a frame held the switch turned off and the last picture drawn before
the seek, while one stored on the same frame played normally held the
switch on and that frame's picture. The machine was the same, but the
states were not the same bytes, and TAStudio's state history check reported
them as bad. ares draws every frame whatever the switch says; the switch
only skips the copy into `g_video`, which writes the whole picture and its
size again every frame drawn, and nothing reads them back. So all four are
now `ECL_INVISIBLE`. The size goes with the picture because it is written
only on frames drawn. A state of the Nintendo 64 test cartridge
(helloworld-cpu, Software renderer) at frame 250 went from 9,429,888 to
8,180,616 bytes.

The owner decided that every core's test script runs Chimera's check for
this (user-decided, 2026-12-10): `run-frontend-gate.sh` plays helloworld-cpu
on the Software renderer, which needs no Vulkan device, and compares the
states at frames 80, 100 and 120 (after the picture appears) stored drawn and not drawn (`chimera-run
--check-turbo-states`). Before the change it named `g_rendering` and
`g_video`; with `g_video` put back into the state on purpose it failed,
naming it. The check runs four times to the last frame given: 300 frames of
helloworld-cpu took 10.9 seconds.

Not done here: the Hardware (Vulkan) renderer. Run with `--gpu` on llvmpipe,
the check finds its states differ in about 770 places (2,300 bytes), first
in volk's `loadedInstance` and then in memory the symbol table does not
name. That is the Vulkan device's own bookkeeping, not the picture handed
out, and it may come from loading a state rather than from drawing; it is
left for its own look.

## 2026-12-12: the Vulkan context id is in no state

After every load Chimera gives a core that draws on the card a new Vulkan
context, with a new id. paraLLEl-RDP's glue kept the id its objects were
made in (`contextId`, a member of the object `Vulkan::Implementation`, in
the guest's heap) to see when a load has taken those objects away. Kept in
a state, the id made two loads of one state store different bytes, and
Chimera's turbo states check, which compares states stored after two loads,
could not pass on the Vulkan renderer. Chimera's owner decided (2026-12-11)
that every core that draws on the card keeps the id out of its states. A
new patch, `0045`, moves it out of the object into one variable in the
guest's invisible memory (miniBox's `ECL_INVISIBLE`), in the sandboxed build
only. After a load it still holds the id from before the load, which is
never the new one, so the RDP is still made again; in a fresh process it
holds the id of the device that process made, or 0, and the RDP is made
again too. A state taken after a load and before the next frame is still
told apart: the id there is the old one.

Measured with Chimera 99aae0d5, whose bridge now gives the same Vulkan
handles after every load of one state, on lavapipe (Mesa 25.2.8, software;
no real card), `chimera-run --gpu --check-turbo-states 80,100,120` with the
Hardware renderer and a movie with nothing pressed:

- The about 770 places found on 2026-12-11 (volk's `loadedInstance` and
  then the heap) were the bridge: with Chimera 99aae0d5 and a package built
  from main, helloworld-cpu differs in 88 bytes in 17 places and
  helloworld-rdp in 87 bytes in 17 places.
- With patch 0045: 80 bytes in 16 places and 79 bytes in 16 places. The id
  is gone; what is left is 256 bytes of the heap (with the names of the
  RDRAM interface's registers beside it, `RI_MODE` and the rest), where the
  first run after the check's first load holds zeros and the later runs
  hold pointers. A copy of `chimera-run` that also compares two drawn runs
  finds exactly the same places between them, so they are not Turbo's: the
  bytes depend on what the process did before the load, not on drawing.
  What leaves them was not found.
- Each check: 4 runs of 120 frames in 11 to 15 seconds.

So `run-frontend-gate.sh` still checks the Software renderer only (the
workflow runs nothing with `--gpu`).

The rewind against a straight run (Chimera's docs/porting-a-core.md),
helloworld-rdp, Hardware renderer, 300 frames: RDRAM and the picture after
frame 300 are the same in a straight run, with a state every 50 frames,
with one rewind to frame 150, and after a load of frame 150's state in a
fresh process. So the RDP is still made again after a load, in the same
process and in a fresh one.

Tests with patch 0045 (jaffanator01, Chimera 99aae0d5): run-gate.sh 32
passed, 0 failed; run-frontend-gate.sh 6 passed, 0 failed, 3 skipped
(console BIOSes), its turbo states test on the Software renderer passing;
Chimera's test-packages 0 failed.

## 2026-12-12: a short string starts as zeros (the Vulkan renderer's turbo states)

The 256 bytes left above were thought to be values of the host process, which
Chimera 414da0c9 (Chimera #810 and #811, miniBox #24 and #25) now keeps out of
guest memory. They were not. With this core built again against that Chimera,
`chimera-run --gpu --check-turbo-states 80,100,120` on the Hardware renderer
still found 76 bytes in 16 places (helloworld-cpu) and 75 bytes in 16 places
(helloworld-rdp), in the same 256 bytes of the heap. A copy of `chimera-run`
with more ways to compare showed:

- two runs from power-on in two processes, no load, store the same state
  (0 bytes apart at frames 80 and 120), so no host value is left;
- two runs that BOTH draw every frame, each after a load of the same state,
  differ in the same 75 bytes, so the bytes are not Turbo's: they depend on
  what ran before the load.

What the bytes are: the names of the eight registers of the RDRAM interface
(`RI_MODE` to `RI_BANK_STATUS`), which ares keeps in a
`static const std::vector<string>` in `RI::Debugger::io`. That list is made
the first time a program uses one of those registers, which is after frame 0,
so in every run of the check it is made again after the load. nall's string
keeps a short text in its own 24 bytes and writes only the text and the zero
after it, and copying a string copies all 24 bytes. The names are made on the
stack and copied into the list, so the bytes after each name held whatever
was on the stack before: addresses in the guest's stack, heap and code. No
state holds the stack, so after a load it holds what ran before the load.
On the Software renderer the stack held the same bytes at that moment after
every load, so its states did not differ.

The fix is patch 0046: a nall string fills its 24 bytes with zeros when it is
made. It is in both builds, the native reference and the sandboxed core, so
they stay the same emulator. It costs 24 bytes written for each string made.
Every other list of register names in the Nintendo 64 (`mi`, `vi`, `ai`,
`pi`, `si`, `rsp`, `rdp`, `rdram`, `dd`) is made the same way, and the patch
covers them all.

Measured on jaffanator01 (Chimera 414da0c9 in its build container, lavapipe
from Mesa 25.2.8; no real card), a movie with nothing pressed, frames 80, 100
and 120:

| | without 0046 | with 0046 |
|---|---|---|
| helloworld-cpu, Hardware (`--gpu`) | differs, 76 bytes in 16 places | the same (states of 98,755,244 to 98,763,436 bytes) |
| helloworld-rdp, Hardware (`--gpu`) | differs, 75 bytes in 16 places | the same (99,152,556 to 99,160,748 bytes) |
| helloworld-cpu, Software | the same (8,180,616 bytes) | the same (8,192,684 bytes) |
| helloworld-rdp, Software | the same (8,680,328 bytes) | the same (8,676,012 bytes) |

Each Hardware check: 4 runs of 120 frames in 7.9 s (helloworld-cpu) and
11.4 s (helloworld-rdp).

`run-frontend-gate.sh` now runs the check on the Hardware renderer too, with
`--gpu`, as Chimera's docs/porting-a-core.md asks of a core with a renderer
that draws on the card. It says SKIP on a computer with no Vulkan, and fails when the
core was not handed a Vulkan device, since a check of a renderer that never
ran proves nothing. The workflow's frontend job already installs Mesa's
software Vulkan (`libvulkan1`, `mesa-vulkan-drivers`).

Also tested with patch 0046:

- The new test broken on purpose: `run-frontend-gate.sh` with the package
  built without 0046 failed the Hardware renderer's test, "frame 80:
  differs: 76 bytes of memory in 16 places", and passed the Software one.
- The rewind against a straight run, helloworld-rdp, Hardware renderer,
  `--gpu`, 300 frames: RDRAM and the picture after frame 300 are the same in
  a straight run, with a state every 50 frames, with one rewind to frame
  150, and after a load of frame 150's state in a fresh process.
- run-gate.sh: 32 passed, 0 failed (in 675 s). run-frontend-gate.sh: 7
  passed, 0 failed, 3 skipped (console BIOSes, and the PlayStation, which
  is always skipped). Chimera's test-packages: 0 failed.

Not proved: a real graphics card, and any game; only the two test
cartridges were checked.

## Mega Drive / Mega CD overscan video width (2026-12-20, chimera#855)

ares' Mega Drive VDP defaults to overscan output (`Screen::_overscan = true`)
and draws `1415` pixels wide (`1495 - 80` for non-MegaLD systems) and up to
`588` lines tall (`294 * 2` in PAL interlaced mode; `243 * 2 = 486` in NTSC
interlaced mode). The waterbox adapter previously declared `GEN`, `32X`,
`MCD`, and `MCD32X` at `1280x480` and clamped `VideoWidthMax = 1280` and
`VideoHeightMax = 576` in `waterbox/machine.cpp`, slicing 135 pixels off the
right edge of every Mega Drive and Mega CD frame (reported on Sega CD *BC
Racers*).

Raised `maxWidth` and `maxHeight` to `1415` and `588` for `GEN`, `32X`, `MCD`,
and `MCD32X` in `waterbox/machines.h` and `waterbox/machines.json`, raised
`VideoWidthMax` to `1415` and `VideoHeightMax` to `588` in
`waterbox/machine.cpp`, and regenerated `waterbox/waterbox.config` via
`waterbox/gen-config.py`. Added a regression test to `waterbox/run-gate.sh`
using a tiny synthetic Mega Drive ROM that verifies both progressive
(`1415x243`) and interlaced (`1415x486`) frames match between native and
sandbox without cropping (confirmed to output `1280x243` before the fix).
Commercial *BC Racers* was not run locally.
