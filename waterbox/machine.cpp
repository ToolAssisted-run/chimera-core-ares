/* machine.cpp - ares, driven as a machine rather than as an application.
 *
 * ares is written to be hosted: a Platform supplies its files, takes its
 * pictures and sound, and is told what the machine's inputs are doing. That is
 * exactly the shape a waterbox core needs, so most of this file is that
 * Platform plus the loading sequence ares' own desktop-ui performs, generalised
 * over every console in waterbox/machines.h.
 *
 * The Nintendo 64's display processor is ares' own, paraLLEl-RDP, on the
 * frontend's Vulkan device through miniBox's bridge (chimera#446): it works
 * on the machine's thread, its writes land in RDRAM at points the machine
 * decides, and what it keeps on the device is kept by the machine too
 * (patches/ares/0032 and after), so a movie replays the same on any card.
 * The bindings between this core's declared inputs and ares' nodes are
 * generated (waterbox/machines.inc), because the order of a controller's
 * buttons is what a movie is written in.
 */
#include <algorithm>
#include "machine.h"
#include "machines.h"
#include "machines.inc"
#include "software-rdp.h"

#include <mia/mia.hpp>
#include <emulibc.h>

#include <string.h>
#include <string>

/* A text a person reads is a key of languages/en.json, each of its
 * arguments after a TEXT_ARG (chimera docs/translations.md). TEXT_ARG is a
 * string of its own so the byte after it is never read as more of its hex. */
#define TEXT_ARG "\x1f"

using namespace ares;

namespace
{
	/* The Nintendo 64's FPU rounding mode is machine state, and ares sets the
	 * HOST's rounding mode to match it while the CPU runs. Anything that runs
	 * between frames expects round-to-nearest, so the mode is swapped in on the
	 * way in and out again on the way out. Without this a savestate taken
	 * mid-run reloads under whatever mode the last game left behind, and
	 * floating point stops being reproducible.
	 */
	struct FenvGuard
	{
		nall::float_env saved;
		nall::float_env *machine;

		FenvGuard(nall::float_env *machine_) : machine(machine_)
		{
			if (machine && machine->getRound() != saved.getRound()) machine->setRound(machine->getRound());
		}

		~FenvGuard()
		{
			if (machine && machine->getRound() != saved.getRound()) saved.setRound(saved.getRound());
		}
	};

	/* Wide enough for the largest picture any declared machine draws; the
	 * package's video.width/height say the same number, generated from the same
	 * table. */
	constexpr int VideoWidthMax = 1280;
	constexpr int VideoHeightMax = 576;
	constexpr int MaxSamplesPerFrame = 4096;

	char g_error[256] = "";
	bool fail(const char *why) { snprintf(g_error, sizeof g_error, "%s", why); return false; }

	int16_t g_audio[MaxSamplesPerFrame * 2];
	int g_audioSamples = 0;

	/* The picture handed out, its size and the drawing switch are in no
	 * savestate (ECL_INVISIBLE): a Turbo seek runs frames without drawing them,
	 * and a state stored on the way must be the same bytes as one stored after
	 * the same frames drawn. Every frame drawn writes the whole picture and its
	 * size again, and nothing reads them back, so they are only output; ares
	 * itself draws every frame whatever the switch says. */
	ECL_INVISIBLE uint32_t g_video[VideoWidthMax * VideoHeightMax];
	ECL_INVISIBLE int g_videoWidth = 0, g_videoHeight = 0;
	ECL_INVISIBLE bool g_rendering = true;

	bool g_inputWasRead = false;
	bool g_pal = false;
	double g_refreshRate = 0.0;
	const machines::Spec *g_spec = nullptr;
	const machines::MachineInputs *g_inputs = nullptr;
	bool g_isN64 = false;
	/* the Nintendo 64 drawn by angrylion, in software (software-rdp.cpp) */
	bool g_softwareRDP = false;
	/* The medium's file name as the project gave it, for the name a written
	 * 64DD disk is exported under. */
	std::string g_mediumFile;
	/* Save data being exported, in the file's byte order (saveData). */
	std::vector<uint8_t> g_saveExport;

	std::shared_ptr<mia::Pak> g_systemPak;
	std::shared_ptr<mia::Pak> g_cartridgePak;
	/* A BIOS that is a medium in its own slot rather than a file inside the
	 * system pak - a PC Engine CD's System Card. See machines.h. */
	std::shared_ptr<mia::Pak> g_firmwarePak;
	/* What went into a slot on the cartridge - a Satellaview memory pack, a
	 * Sufami Turbo minicart - and which SubSlot it was. See machines.h. */
	struct SubCart { std::shared_ptr<mia::Pak> pak; const machines::SubSlot *slot = nullptr; };
	std::vector<SubCart> g_subs;
	Node::System g_root;

	/* What each declared input binds to, resolved once at init. A null entry is
	 * an input the machine does not have this time - a port left empty. */
	std::vector<Node::Input::Button> g_buttons;

	/* The tape transport (chimera#134). ares' tape is a peripheral with a
	 * transport rather than a node of inputs - Tape::allocate declares
	 * setSupportPlay(true) and the machine samples nothing while it is stopped
	 * - so "Tape Play" and "Tape Stop" have no node to resolve. Their declared
	 * paths begin with '@' and are answered here instead.
	 *
	 * g_tapeAction is parallel to g_buttons: 0 for an ordinary button, 1 for
	 * play, 2 for stop. Keeping it parallel means the wire indices a movie
	 * records need no special case anywhere else. */
	ares::Node::Tape g_tape;
	std::vector<unsigned char> g_tapeAction;
	std::vector<Node::Input::Axis> g_axes;

	/* What was last pushed into each node.
	 *
	 * A frontend pushes a button only when it CHANGES - crossing the boundary
	 * every frame for every button of four controllers is not free - and after
	 * loading a state it pushes all of them again, because the state rewrote
	 * whatever the guest believed was held. That resend is correct and cannot
	 * be given up: without it the machine would keep the buttons the state
	 * carried rather than the ones the movie asks for.
	 *
	 * It is also, for one machine, destructive. ares presses the Neo Geo
	 * Pocket's power button ITSELF - the BIOS halts and CPU::main() calls
	 * setValue(true) on that node to boot the machine on the user's behalf -
	 * and CPU::pollPowerButton() then drives the NMI line from the same node.
	 * The node is machine state as much as it is an input. A frontend resending
	 * "power not held" over ares' own value asserts that NMI, and the machine
	 * that comes back from a state is not the machine that was saved: 12KB of
	 * RAM diverges within a frame, and it fails as a desync a long way from
	 * here.
	 *
	 * So the change detection lives HERE, below the boundary, where it is guest
	 * memory and travels in the savestate. A push that says what the last push
	 * said is dropped, whatever the machine has done to the node since; a push
	 * that says something new goes through as it always did. After a state load
	 * these hold what they held at that frame, so the frontend's resend is
	 * exactly the no-op it should be.
	 *
	 * It starts at what the nodes hold when they are bound - released, every
	 * one - rather than at "nothing yet". A frontend does not push a button
	 * that is already released, so "nothing yet" would still be the answer for
	 * the power button when the first state load forces a resend, and that
	 * resend would go through and undo the machine's own press. Released is not
	 * a guess: ares builds every button node holding false.
	 *
	 * Buttons only: an axis is a value rather than a latch, no machine here
	 * writes one behind the frontend's back, and the frontend sends them every
	 * frame regardless. */
	std::vector<unsigned char> g_buttonPushed;
	std::vector<Node::Audio::Stream> g_streams;

	struct ChimeraPlatform : ares::Platform
	{
		auto attach(Node::Object node) -> void override
		{
			/* ares resamples its audio to whatever the host asks for. 44100 is
			 * what the package declares. */
			if (auto stream = node->cast<Node::Audio::Stream>())
			{
				stream->setResamplerFrequency(44100);
				g_streams.push_back(stream);
			}
		}

		auto detach(Node::Object node) -> void override
		{
			if (auto stream = node->cast<Node::Audio::Stream>())
			{
				for (auto it = g_streams.begin(); it != g_streams.end(); ++it)
					if (*it == stream) { g_streams.erase(it); break; }
			}
		}

		auto pak(Node::Object node) -> std::shared_ptr<vfs::directory> override
		{
			/* The system node is the machine itself; anything else asking is the
			 * medium in its slot. */
			if (g_root && node == g_root) return g_systemPak ? g_systemPak->pak : nullptr;

			/* A cartridge's own slot. Asked for by a different node than the
			 * cartridge itself, so it is answered before anything else. */
			/* Answered by the node's name AND the slot it sits in: a Sufami
			 * Turbo's two minicarts are both "Sufami Turbo Cartridge". */
			for (const SubCart &sub : g_subs)
			{
				if (node->name() != sub.slot->node) continue;
				auto parent = node->parent().lock();
				if (parent && parent->name() == sub.slot->port) return sub.pak->pak;
			}

			/* The card slot of a machine whose BIOS is a medium. Asked for
			 * before the disc tray is, and by a different node, so it is
			 * answered before anything else looks at the medium. */
			if (g_firmwarePak && g_spec != nullptr && g_spec->firmwareNode != nullptr
				&& node->name() == g_spec->firmwareNode)
			{
				return g_firmwarePak->pak;
			}

			auto pak = g_cartridgePak ? g_cartridgePak->pak : nullptr;
			if (!pak) return nullptr;

			/* A tape deck asks this the same way a cartridge slot does, and
			 * every MSX has both. Handed a cartridge, ares' tape reads the
			 * frequency it is meant to play at, gets nothing, and divides by
			 * it - which killed the process before the first frame. An MSX with
			 * a cartridge in it did exactly that in the shipped core; only a
			 * machine with no medium at all was ever put through the gate, and
			 * that is the one case where nothing is handed over.
			 *
			 * A tape pak says it is one by carrying the rate it plays at. So a
			 * deck is handed a medium only when the medium is a tape, and
			 * otherwise nothing - which ares reads as an empty deck. */
			if (std::dynamic_pointer_cast<ares::Core::Tape>(node)
				&& !pak->attribute("frequency"))
			{
				return nullptr;
			}

			/* A machine with more than one slot says which of them the medium
			 * goes in (see machines.h). A Mega CD has a disc tray AND a
			 * cartridge slot, and the tray is the one holding the game. */
			if (g_spec != nullptr && g_spec->mediumNode != nullptr
				&& node->name() != g_spec->mediumNode)
			{
				return nullptr;
			}
			return pak;
		}

		/* A machine can have more than one of these - a Mega Drive has the
		 * YM2612 and the PSG, a Mega CD adds two more - and they are separate
		 * voices of one output, not separate outputs. So a sample is taken from
		 * EVERY stream and the samples are summed, and only when every stream
		 * has one waiting: reading them out of step lets the streams slide
		 * against each other. That is ares' own rule, in desktop-ui.
		 *
		 * ares calls this once per stream, so it runs as often as there are
		 * voices and does nothing on all but the call that completes the set.
		 *
		 * Taking each stream's samples in turn instead - which is what this did
		 * - concatenates the voices rather than mixing them: a Mega Drive frame
		 * came out twice as long, PSG followed by FM, and the frontend heard
		 * both at double speed. */
		auto audio(Node::Audio::Stream) -> void override
		{
			if (g_streams.empty()) return;

			auto clamp16 = [](double v) -> int16_t {
				double scaled = v * 32768.0;
				if (scaled > 32767.0) scaled = 32767.0;
				if (scaled < -32768.0) scaled = -32768.0;
				return (int16_t)scaled;
			};

			for (;;)
			{
				for (auto &stream : g_streams) if (!stream->pending()) return;

				double left = 0.0, right = 0.0;
				for (auto &stream : g_streams)
				{
					/* read() only writes as many channels as the stream has, so
					 * a monaural voice leaves the second slot untouched - it has
					 * to be zeroed here and doubled, or the right channel is
					 * whatever the stack held. */
					double buffer[2] = {0.0, 0.0};
					uint32_t channels = stream->read(buffer);
					left += buffer[0];
					right += channels == 1 ? buffer[0] : buffer[1];
				}

				if (g_audioSamples >= MaxSamplesPerFrame) continue;
				g_audio[g_audioSamples * 2 + 0] = clamp16(left);
				g_audio[g_audioSamples * 2 + 1] = clamp16(right);
				g_audioSamples++;
			}
		}

		/* Every machine draws through ares' own screen node, which hands over
		 * finished ARGB8888 rows - the Nintendo 64 too, from paraLLEl-RDP's
		 * scanout. */
		auto video(Node::Video::Screen, const u32 *data, u32 pitch, u32 width, u32 height) -> void override
		{
			if (!g_rendering || data == nullptr) return;
			if (width > VideoWidthMax) width = VideoWidthMax;
			if (height > VideoHeightMax) height = VideoHeightMax;
			u32 stride = pitch / sizeof(u32);
			/* paraLLEl-RDP hands over a progressive picture at its 240 lines
			 * (288 for PAL): each line is shown twice, so a Nintendo 64's
			 * picture is 640x480 (576) whatever its mode, as it has always been
			 * here. */
			if (g_isN64 && height > 1 && height <= 288 && height * 2 <= VideoHeightMax)
			{
				for (u32 y = 0; y < height; y++)
				{
					const u32 *row = data + (size_t)y * stride;
					memcpy(g_video + (size_t)(2 * y) * width, row, width * sizeof(u32));
					memcpy(g_video + (size_t)(2 * y + 1) * width, row, width * sizeof(u32));
				}
				g_videoWidth = (int)width;
				g_videoHeight = (int)height * 2;
				return;
			}
			for (u32 y = 0; y < height; y++)
			{
				memcpy(g_video + (size_t)y * width, data + (size_t)y * stride, width * sizeof(u32));
			}
			g_videoWidth = (int)width;
			g_videoHeight = (int)height;
		}

		/* Every machine tells ares what it actually refreshes at, out of its own
		 * clock: a Game Boy is 4194304/(456*154) = 59.7275Hz, not 60. The
		 * frontend needs that for the length of a movie and for keeping sound in
		 * step with picture, so it is taken from the machine rather than
		 * guessed. */
		auto refreshRateHint(double refreshRate) -> void override
		{
			/* A television's band. The Atari 2600 counts the lines its program
			 * actually drew, and the first frames of a cartridge are not a
			 * picture yet - one of them hinted 4.6Hz - so a figure outside what
			 * a screen could be is not an answer, it is a machine still waking
			 * up. 75.5Hz for the WonderSwan is the highest anything here says. */
			if (refreshRate > 20.0 && refreshRate < 130.0) g_refreshRate = refreshRate;
		}

		auto input(Node::Input::Input node) -> void override
		{
			/* A frame in which the machine polled a controller is a frame the
			 * player's input reached. ares announces every read. */
			(void)node;
			g_inputWasRead = true;
		}
	};

	ChimeraPlatform *g_platform = nullptr;

	nall::float_env *machineFenv(void)
	{
		return g_isN64 ? &Nintendo64::cpu.fenv : nullptr;
	}

	/* One setting has to name a device across twenty-one machines whose devices
	 * are not called the same thing - a Nintendo 64 has a "Gamepad", a Mega
	 * Drive a "Control Pad", a Neo Geo an "Arcade Stick" - and the setting
	 * carries an id, not ares' own display name. So the two are matched on
	 * letters alone: case ignored, and spaces dropped, which turns "controlPad"
	 * and "Control Pad" into the same word.
	 *
	 * Without this the settings were the Nintendo 64's, spelt its way, and a
	 * project that carried them - which every project the frontend makes does,
	 * because a declared setting always has a value - refused to load on every
	 * machine with a controller port in it. The gate never saw it: the gate
	 * writes only {"machine": ...} and leaves the ports unmentioned. */
	static bool sameDeviceName(const char *a, const nall::string &b)
	{
		const char *p = a;
		const char *q = b.data();
		for (;;)
		{
			while (*p == ' ' || *p == '-' || *p == '_') p++;
			while (*q == ' ' || *q == '-' || *q == '_') q++;
			if (*p == 0 || *q == 0) return *p == 0 && *q == 0;
			char lp = (*p >= 'A' && *p <= 'Z') ? (char)(*p + 32) : *p;
			char lq = (*q >= 'A' && *q <= 'Z') ? (char)(*q + 32) : *q;
			if (lp != lq) return false;
			p++; q++;
		}
	}

	/* A port that is the machine's own keyboard (see connectPorts). */
	static bool isBuiltInKeyboard(const ares::Node::Port &port)
	{
		return port->name() == "Keyboard";
	}

	/* Whether a device name is a built-in keyboard's, on any machine this core
	 * offers: MSX "Japanese", ZX Spectrum "Original". */
	static bool namesBuiltInKeyboard(const char *device)
	{
		return sameDeviceName(device, nall::string{"Japanese"}) || sameDeviceName(device, nall::string{"Original"});
	}

	/* Writes back whatever the project said about ares' own settings.
	 *
	 * These are not decoration. A Game Boy's DMG revision, a Master System's VDP
	 * revision, whether the boot ROM is skipped, whether frames are blended into
	 * each other - each changes what the machine does or what it draws, so each
	 * has to be part of what a movie pins. The package declares them (they are
	 * enumerated out of ares by gen-machines), the frontend offers the ones that
	 * belong to the machine being loaded, and this puts them back.
	 *
	 * Before power(), because that is when ares latches a setting into the
	 * hardware it configures. */
	void applySettings(const machine::Config &config)
	{
		if (config.lookupSetting == nullptr || g_inputs == nullptr) return;
		for (int i = 0; i < g_inputs->settingCount; i++)
		{
			const auto &decl = g_inputs->settings[i];
			char value[128];
			if (!config.lookupSetting(decl.key, value, (int)sizeof value)) continue;

			/* find() matches a node's EXACT identity, and Setting is the base -
			 * a Boolean answers to "setting.boolean" and never to "setting", so
			 * asking for the base finds nothing at all. Each concrete kind is
			 * asked in turn; writeValue is the shared interface once one
			 * answers, so nothing here needs to know which it was. */
			if (auto n = g_root->find<Node::Setting::Boolean>(decl.path)) { n->writeValue(value); continue; }
			if (auto n = g_root->find<Node::Setting::Natural>(decl.path)) { n->writeValue(value); continue; }
			if (auto n = g_root->find<Node::Setting::Integer>(decl.path)) { n->writeValue(value); continue; }
			if (auto n = g_root->find<Node::Setting::Real>(decl.path))    { n->writeValue(value); continue; }
			if (auto n = g_root->find<Node::Setting::String>(decl.path))  { n->writeValue(value); continue; }
		}
	}

	/* Plugs in whatever the config asked for, port by port, and binds the
	 * declared inputs to the nodes that now exist. */
	bool connectPorts(const machine::Config &config)
	{
		/* Nothing said at all: the machine's ordinary controller goes in its
		 * first port, which is what almost every run wants. What that controller
		 * is called differs between machines, so it is asked of the port rather
		 * than assumed. "default" says the same thing out loud, and is what the
		 * package ships as port 1's value. */
		bool nobodySaid = true;
		for (auto &p : config.port) if (p != nullptr) nobodySaid = false;

		int index = 0;
		for (auto &port : g_root->find<Node::Port>())
		{
			if (port->supported().empty()) continue;  /* a media slot, not a controller port */
			/* A machine's own keyboard (MSX, ZX Spectrum) is part of the
			 * machine, not something plugged into it: always there, with its
			 * one layout, and not a port the project numbers. ares declares it
			 * as a port ahead of the joystick ports, and counting it made
			 * "Controller Port 1" the MSX keyboard - so a gamepad there was
			 * refused (chimera#141). */
			if (isBuiltInKeyboard(port))
			{
				if (!port->allocate(port->supported().front())) return fail("error.no_keyboard");
				port->connect();
				continue;
			}
			if (index >= 8) break;
			const char *device = config.port[index];
			const char *accessory = config.portAccessory[index];
			nall::string first;
			bool wantsDefault = device != nullptr && sameDeviceName(device, nall::string{"default"});
			if (wantsDefault || (device == nullptr && index == 0 && nobodySaid))
			{
				first = port->supported().front();
				device = first;
			}
			else if (device == nullptr) device = "";
			index++;
			if (!*device) continue;
			/* A project written before the keyboard stopped being numbered may
			 * name it here ("japanese", "original"): it is connected already. */
			if (namesBuiltInKeyboard(device)) continue;

			/* The id has to become the name ares knows this port's device by. */
			nall::string resolved;
			for (auto &supported : port->supported())
				if (sameDeviceName(device, supported)) { resolved = supported; break; }
			if (!resolved) return fail("error.no_device");

			auto peripheral = port->allocate(resolved);
			if (!peripheral) return fail("error.no_device");
			port->connect();

			if (accessory != nullptr && *accessory)
			{
				bool plugged = false;
				for (auto &slot : peripheral->find<Node::Port>())
				{
					slot->allocate(accessory);
					slot->connect();
					plugged = true;
					break;
				}
				if (!plugged) return fail("error.no_accessory_slot");
			}
		}
		return true;
	}

	void bindInputs(void)
	{
		g_buttons.clear();
		g_axes.clear();
		g_buttonPushed.clear();
		if (g_inputs == nullptr) return;
		g_tape.reset();
		g_tapeAction.clear();
		for (int i = 0; i < g_inputs->buttonCount; i++)
		{
			const char *path = g_inputs->buttons[i].path;
			if (path != nullptr && path[0] == '@')
			{
				/* a transport, not a node: see g_tapeAction */
				g_buttons.push_back(nullptr);
				g_tapeAction.push_back(std::strstr(path, "/play") != nullptr ? 1 : 2);
				continue;
			}
			g_buttons.push_back(g_root->find<Node::Input::Button>(path));
			g_tapeAction.push_back(0);
		}
		if (!g_tapeAction.empty())
		{
			/* One tape per machine on everything this core offers. Found once
			 * here rather than per press, because find() walks the graph. */
			/* The deck holds a tray and the tray holds the tape:
			 *   Tape Deck (Peripheral) / Tray (Port) / <name> (Tape)
			 * The leaf's name is the machine's, so both are tried. find()
			 * wants the whole path - the bare leaf name finds nothing, which
			 * is how the first version of this silently did nothing at all. */
			g_tape = g_root->find<ares::Node::Tape>("Tape Deck/Tray/ZX Spectrum Tape");
			if (!g_tape) g_tape = g_root->find<ares::Node::Tape>("Tape Deck/Tray/MSX Tape");
			if (getenv("CHIMERA_TAPE_DEBUG"))
				fprintf(stderr, "tape: %s\n", g_tape ? "found" : "NOT FOUND");
		}
		for (int i = 0; i < g_inputs->axisCount; i++)
		{
			g_axes.push_back(g_root->find<Node::Input::Axis>(g_inputs->axes[i].path));
		}
		g_buttonPushed.assign(g_buttons.size(), 0);
		for (size_t i = 0; i < g_buttons.size(); i++)
		{
			if (auto &node = g_buttons[i]) g_buttonPushed[i] = node->value() ? 1 : 0;
		}
	}

	/* ---- what the machine is made of ---- */

	struct Domain { const char *name; uint8_t *data; int64_t size; int writable; };
	Domain g_domains[8];
	int g_domainCount = 0;

	void publish(const char *name, void *data, int64_t size, int writable)
	{
		if (!data || size <= 0) return;
		if (g_domainCount >= (int)(sizeof g_domains / sizeof *g_domains)) return;
		g_domains[g_domainCount++] = {name, (uint8_t *)data, size, writable};
	}

	/* Only the Nintendo 64 publishes blocks: its memory IS blocks, and a
	 * digest over eight megabytes wants a pointer rather than eight million
	 * calls. Every other machine is covered by the buses below, which ares
	 * gives us for free. */
	void publishDomains(void)
	{
		g_domainCount = 0;
		if (!g_isN64) return;
		using namespace ares::Nintendo64;
		publish("RDRAM", rdram.ram.data, (int64_t)rdram.ram.size, 1);
		publish("RSP DMEM", rsp.dmem.data, (int64_t)rsp.dmem.size, 1);
		publish("RSP IMEM", rsp.imem.data, (int64_t)rsp.imem.size, 1);
		publish("PIF RAM", pif.ram.data, (int64_t)pif.ram.size, 1);
		publish("Cartridge ROM", cartridge.rom.data, (int64_t)cartridge.rom.size, 0);
		publish("SRAM", cartridge.ram.data, (int64_t)cartridge.ram.size, 1);
		publish("EEPROM", cartridge.eeprom.data, (int64_t)cartridge.eeprom.size, 1);
		publish("Flash", cartridge.flash.data, (int64_t)cartridge.flash.size, 1);
	}

	std::vector<Node::Debugger::Memory> g_buses;
	/* ares' node->name() hands back a string BY VALUE, so a (const char*) taken
	 * from it dangles the moment the expression ends. The names are copied here
	 * once instead, where they live as long as the machine does. */
	std::vector<std::string> g_busNames;

	void publishBuses(void)
	{
		g_buses = g_root->find<Node::Debugger::Memory>();
		/* A Nintendo 64's buses in the order of its blocks (publishDomains,
		 * RDRAM first), the rest after: the blocks are hidden from memory tools
		 * (waterbox.cpp, GetMemoryDomainHidden), and a tool opens on the first
		 * memory it lists - which was the cartridge's ROM in ares' own order. */
		if (g_domainCount > 0)
		{
			auto rank = [](const Node::Debugger::Memory &bus) {
				const std::string name = (const char *)bus->name();
				for (int i = 0; i < g_domainCount; i++)
					if (name == g_domains[i].name || name == std::string("Cartridge ") + g_domains[i].name) return i;
				return g_domainCount;
			};
			std::stable_sort(g_buses.begin(), g_buses.end(),
				[&](const Node::Debugger::Memory &a, const Node::Debugger::Memory &b) { return rank(a) < rank(b); });
		}
		g_busNames.clear();
		for (auto &bus : g_buses) g_busNames.push_back((const char *)bus->name());
	}
}

namespace machine
{
	const char *error(void) { return g_error; }

	const char *gameRegion(const char *machineId, const char *romFile)
	{
		const machines::Spec *spec = machines::find(machineId ? machineId : "N64");
		if (spec == nullptr || spec->configPal == nullptr || spec->miaMedium == nullptr || romFile == nullptr || !*romFile)
			return nullptr;
		auto medium = mia::Medium::create(spec->miaMedium);
		if (!medium || medium->load(romFile) != successful) return nullptr;
		/* "NTSC", "PAL", or a list such as "NTSC-J, NTSC-U, PAL" for a game
		 * made for several, which suggests nothing */
		bool ntsc = false, pal = false;
		const string regions = medium->pak->attribute("region");
		for (auto &region : nall::split_and_strip(regions, ","))
		{
			if (region.beginsWith("NTSC")) ntsc = true;
			else if (region.beginsWith("PAL")) pal = true;
		}
		return pal == ntsc ? nullptr : pal ? "pal" : "ntsc";
	}

	/* Takes the machine apart in the order ares' own frontend does
	 * (desktop-ui Emulator::unload: root->unload(), then the root dropped),
	 * with every node this file still holds let go first. Left to the static
	 * destructors at exit, the nodes went in whatever order the linker chose:
	 * a ZX Spectrum's tape node outlived the Tape object its unload callback
	 * captures, and the native runner segfaulted in Tape::unload freeing that
	 * object's buffer after printing a correct digest. */
	void shutdown(void)
	{
		g_buttons.clear();
		g_axes.clear();
		g_buttonPushed.clear();
		g_tape.reset();
		g_tapeAction.clear();
		g_streams.clear();
		g_buses.clear();
		g_busNames.clear();
		for (auto &d : g_domains) d = Domain{};
		g_domainCount = 0;
		if (g_root)
		{
			g_root->unload();
			g_root.reset();
		}
		softwareRdp::stop();
		g_cartridgePak.reset();
		g_subs.clear();
		g_firmwarePak.reset();
		g_systemPak.reset();
	}

	/* A Nintendo 64 cartridge's save chip, filled from the project's save
	 * data. mia has already made the chip's file in the cartridge's pak - the
	 * size the game database gives it, all 0xff - and the cartridge loads it
	 * from there when it is plugged in, so the save data only has to be put in
	 * that file. It is the file Export Save Data wrote, in the byte order ares
	 * reads, and it must be the chip's size: a save of another size is a save
	 * for another chip or another game, and is refused rather than cut. */
	static bool seedSave(const char *path)
	{
		auto bytes = file::read(path);
		if (bytes.empty()) return fail("error.save_not_opened");
		for (const char *name : {"save.ram", "save.eeprom", "save.flash"})
		{
			auto fp = g_cartridgePak->pak->write(name);
			if (!fp) continue;
			if ((uint64_t)bytes.size() != (uint64_t)fp->size())
			{
				snprintf(g_error, sizeof g_error,
					"error.save_size" TEXT_ARG "%llu" TEXT_ARG "%llu",
					(unsigned long long)bytes.size(), (unsigned long long)fp->size());
				return false;
			}
			fp->write({bytes.data(), bytes.size()});
			return true;
		}
		return fail("error.no_save_chip");
	}

	bool init(const Config &config)
	{
		g_error[0] = 0;

		g_spec = machines::find(config.machine ? config.machine : "N64");
		if (g_spec == nullptr) return fail("error.no_machine");
		/* Every machine ares builds through Nintendo64::load is a Nintendo 64:
		 * the 64DD is the same machine with a drive under it. Asking by ID once
		 * caught the one and missed the other. The question is which MACHINE
		 * this is, so ask that. */
		g_isN64 = g_spec->load == ares::Nintendo64::load;
		g_mediumFile = config.romFile ? config.romFile : "";
		g_pal = config.pal && g_spec->configPal != nullptr;
		g_refreshRate = 0.0;
		g_streams.clear();

		g_inputs = nullptr;
		for (auto &entry : kMachineInputs)
		{
			if (nall::string{entry.id} == g_spec->id) g_inputs = &entry;
		}

		g_platform = new ChimeraPlatform;
		ares::platform = g_platform;

		/* mia is ares' own media layer: it reads the cartridge, works out its
		 * region and what kind of save chip it has, and hands back the pak the
		 * machine expects. Using it rather than a loader of our own is what
		 * makes each additional machine a table entry. */
		g_systemPak = mia::System::create(g_spec->miaSystem);
		if (!g_systemPak) return fail("error.no_system");
		/* A machine that needs a console BIOS is handed the file it was mounted
		 * as; one that carries its own boot code is handed nothing. */
		string firmware;
		if (g_spec->firmware != nullptr)
		{
			/* The frontend mounts a firmware under the id the package declares
			 * it by, so the id IS the file name and nothing has to be passed.
			 * run-native overrides it with a host path, which is the only place
			 * a path is ever spoken. */
			firmware = (config.firmwareFile && *config.firmwareFile) ? config.firmwareFile
			                                                        : g_spec->firmware;
		}
		if (g_spec->firmwareMedium != nullptr)
		{
			/* The BIOS is a cartridge, so it is read as one and the system pak
			 * is loaded with nothing: a PC Engine CD's System Card is an
			 * ordinary HuCard in the cartridge slot, not a file the system pak
			 * holds. See machines.h. */
			g_firmwarePak = mia::Medium::create(g_spec->firmwareMedium);
			if (!g_firmwarePak) return fail("error.no_firmware_medium");
			if (g_firmwarePak->load(firmware) != successful)
			{
				return fail("error.bios_not_loaded");
			}
			if (g_systemPak->load() != successful)
			{
				return fail("error.system_pak");
			}
		}
		else if (g_spec->extraFirmware != nullptr)
		{
			/* A machine with more than one BIOS file. mia takes them together -
			 * loadMultiple is its own interface for exactly this - and the
			 * order is the order machines.h lists them in, because that is what
			 * the system pak reads them as. Each is mounted under its id, so
			 * the ids ARE the names; run-native, which speaks paths, puts them
			 * beside the first one. */
			std::vector<string> firmwares;
			firmwares.push_back(firmware);
			const string dir = Location::path(firmware);
			for (const char *const *extra = g_spec->extraFirmware; *extra != nullptr; extra++)
			{
				firmwares.push_back(string{dir, *extra});
			}
			if (!g_systemPak->loadMultiple(firmwares))
			{
				return fail("error.bios_not_loaded");
			}
		}
		else if (g_systemPak->load(firmware) != successful)
		{
			return fail(g_spec->firmware ? "error.bios_not_loaded"
			                             : "error.system_pak");
		}

		/* The reference runner's PIF ROM, if it was given one: the machine then
		 * boots the way hardware does, which is what the boot leg compares the
		 * HLE boot against. Nothing in a shipped core ever sets this. */
		if (config.pifRomFile && *config.pifRomFile && g_isN64)
		{
			auto rom = file::read(config.pifRomFile);
			if (rom.empty()) return fail("error.pif");
			g_systemPak->pak->append(config.pal ? "pif.pal.rom" : "pif.ntsc.rom", rom);
		}

		bool haveMedium = config.romFile != nullptr && *config.romFile;
		if (!haveMedium && !g_spec->bootsWithoutMedium) return fail("error.no_file");
		if (haveMedium)
		{
			g_cartridgePak = mia::Medium::create(g_spec->miaMedium);
			if (!g_cartridgePak) return fail("error.no_medium");
			/* mia says WHY, and the reason is the difference between "this file is
			 * not for this machine" and "this machine wants a database this core
			 * does not carry". Passing it on costs nothing and saves an hour. */
			auto result = g_cartridgePak->load(config.romFile);
			if (result != successful)
			{
				static const char *why[] = {
					"error.why.loaded", "error.why.no_file", "error.why.no_database",
					"error.why.not_in_database", "error.why.not_found",
					"error.why.not_a_game",
					"error.why.medium",
					"error.why.other_machine",
					"error.why.manifest", "error.why.needs_firmware", "error.why.not_loaded",
				};
				int at = (int)result.result;
				const char *reason = (at >= 0 && at < (int)(sizeof why / sizeof *why))
					? why[at] : "error.why.not_loaded";
				if (result.info)
				{
					snprintf(g_error, sizeof g_error, "error.game_not_loaded_info" TEXT_ARG "%s" TEXT_ARG "%s",
						reason, (const char *)result.info);
					return false;
				}
				snprintf(g_error, sizeof g_error, "error.game_not_loaded" TEXT_ARG "%s", reason);
				return false;
			}
		}

		/* The project's save data goes into the cartridge's save chip before
		 * the cartridge is plugged in, the way mia would have put a save file
		 * of its own there. */
		if (config.saveFile != nullptr && *config.saveFile)
		{
			if (!g_isN64 || !g_cartridgePak)
				return fail("error.save_n64_only");
			if (!seedSave(config.saveFile)) return false;
		}

		/* Something in a slot ON the cartridge. Which slot is decided by the
		 * file's extension, because a Super Famicom cartridge may have any of
		 * three and the file is what says which. See machines.h. */
		g_subs.clear();
		for (const char *subFile : { config.subRomFile, config.subRomFile2 })
		{
			if (subFile == nullptr || !*subFile) continue;
			if (g_spec->subSlots == nullptr) return fail("error.no_slot");
			const machines::SubSlot *found = nullptr;
			string ext = Location::suffix(subFile).trimLeft(".", 1L).downcase();
			for (const machines::SubSlot *slot = g_spec->subSlots; slot->extensions != nullptr; slot++)
			{
				/* a slot an earlier file already took is not offered again: a
				 * second minicart goes into slot B */
				bool taken = false;
				for (const SubCart &sub : g_subs) taken = taken || nall::string{sub.slot->port} == slot->port;
				if (taken) continue;
				/* a space separated list, matched whole: "gb" must not match
				 * inside "gbc" */
				const char *at = slot->extensions;
				while (*at != '\0')
				{
					const char *end = at;
					while (*end != '\0' && *end != ' ') end++;
					if ((size_t)(end - at) == ext.size()
						&& memcmp(at, ext.data(), ext.size()) == 0)
					{
						found = slot;
						break;
					}
					at = (*end == '\0') ? end : end + 1;
				}
				if (found != nullptr) break;
			}
			if (found == nullptr) return fail("error.no_slot");
			auto subPak = mia::Medium::create(found->miaMedium);
			if (!subPak) return fail("error.no_medium");
			auto subResult = subPak->load(subFile);
			if (subResult != successful)
			{
				snprintf(g_error, sizeof g_error,
					"error.second_cart" TEXT_ARG "%d" TEXT_ARG "%s" TEXT_ARG "%s",
					(int)subResult.result,
					subResult.info ? ": " : "",
					subResult.info ? (const char *)subResult.info : "");
				return false;
			}
			g_subs.push_back({subPak, found});
		}

		if (g_isN64)
		{
			Nintendo64::cpu.bootProbe = config.bootProbe;
			Nintendo64::rtcEpoch = config.initTimeUnix;
			g_videoWidth = 640;
			g_videoHeight = g_pal ? 576 : 480;

		}

		/* Whatever this machine has to be told before it is built - which
		 * implementation of a chip to use, that its power-on state is to be
		 * pinned rather than drawn from the host. See machines.h. */
		if (g_spec->option != nullptr && g_spec->options != nullptr)
		{
			for (const machines::Option *o = g_spec->options; o->name != nullptr; o++)
			{
				g_spec->option(o->name, o->value);
			}
		}
		/* The Nintendo 64's CPU and RSP: ares' recompilers unless the project
		 * asks for the interpreters (setting n64Cpu, chimera#315). The code
		 * they generate is guest memory, so a savestate carries it and a
		 * machine put back to a frame runs on exactly as it did. */
		if (g_isN64) g_spec->option("Recompiler", config.interpreter ? "false" : "true");
		/* paraLLEl-RDP draws, on a Vulkan device, or angrylion in software
		 * (chimera#481), and the picture comes through ares' screen node as
		 * every other machine's does. */
		g_softwareRDP = g_isN64 && config.softwareRDP;
		if (g_softwareRDP) g_spec->option("Enable GPU acceleration", "false");
		else if (g_isN64)
		{
			g_spec->option("Enable GPU acceleration", "true");
			/* The two picture settings, as paraLLEl-RDP has them: fastVI leaves
			 * out the video interface's filters, bobDeinterlace shows each
			 * field of an interlaced picture doubled rather than woven with the
			 * one before. Neither changes the machine, only its picture. */
			g_spec->option("Disable Video Interface Processing", config.fastVI ? "true" : "false");
			g_spec->option("Weave Deinterlacing", config.bobDeinterlace ? "false" : "true");
		}

		const char *name = g_pal ? g_spec->configPal : g_spec->configNtsc;
		/* The Japanese form, where the machine has one and its setting asks
		 * for it (machines.h, configNtscJ): an NTSC machine only */
		if (!g_pal && g_spec->configNtscJ != nullptr && g_spec->ntscJSetting != nullptr && config.lookupSetting != nullptr)
		{
			char value[64];
			if (config.lookupSetting(g_spec->ntscJSetting, value, (int)sizeof value) && !strcmp(value, g_spec->ntscJValue))
				name = g_spec->configNtscJ;
		}
		if (name == nullptr) name = g_spec->configNtsc ? g_spec->configNtsc : g_spec->configPal;
		if (!g_spec->load(g_root, name)) return fail("error.not_built");

		/* Every machine has a slot for its medium, and it is the one port that
		 * takes no device name. */
		for (auto &port : g_root->find<Node::Port>())
		{
			if (!port->supported().empty()) continue;
			if (g_spec->portLeftEmpty != nullptr && port->name() == g_spec->portLeftEmpty) continue;
			port->allocate();
			port->connect();
		}

		/* A slot on the CARTRIDGE only exists once the cartridge does, and the
		 * sweep above walked the tree as it was before that. So the second
		 * cartridge goes in here, by the port path the SubSlot names - which is
		 * relative to the cartridge, not to the machine.
		 *
		 * A base cartridge without that slot is a real mistake and is said so:
		 * a Satellaview pack needs a BS-X cartridge to go into, and an ordinary
		 * Super Famicom game silently ignoring the second file is how somebody
		 * spends an afternoon wondering why nothing changed. */
		for (const SubCart &sub : g_subs)
		{
			Node::Port slot;
			for (auto &port : g_root->find<Node::Port>())
			{
				if (port->name() == sub.slot->port) { slot = port; break; }
			}
			if (!slot) return fail("error.cartridge_no_slot");
			slot->allocate();
			slot->connect();
		}

		if (!connectPorts(config)) return false;
		applySettings(config);

		FenvGuard guard(machineFenv());
		g_root->power();
		/* The Nintendo 64's RDP device, made now rather than at the first
		 * frame (where ares makes it): a computer whose card cannot draw it -
		 * no Vulkan 1.1, or no 8- and 16-bit storage buffers - is told so here
		 * instead of being shown a black screen. Software has no device. */
		if (g_softwareRDP) softwareRdp::start(config.fastVI, config.bobDeinterlace);
		else if (g_isN64)
		{
			Nintendo64::vulkan.load({});
			if (!Nintendo64::vulkan.implementation) return fail("error.n64_needs_vulkan");
		}
		bindInputs();
		publishDomains();
		publishBuses();
		return true;
	}

	void setButton(int index, bool held)
	{
		if (index < 0 || index >= (int)g_buttons.size()) return;
		if (index < (int)g_buttonPushed.size())
		{
			/* said before, and nothing new to say: see g_buttonPushed */
			if (g_buttonPushed[index] == (unsigned char)held) return;
			g_buttonPushed[index] = (unsigned char)held;
		}
		if (index < (int)g_tapeAction.size() && g_tapeAction[index] != 0)
		{
			/* Act on the PRESS only. A release must not stop a running tape,
			 * and a frontend resends every button after a state load - the
			 * tape's own `playing` came back in that state, so a resend that
			 * said "not held" undoing it would be the machine losing what it
			 * had just restored. */
			if (held && g_tape)
			{
				if (g_tapeAction[index] == 1) g_tape->play();
				else g_tape->stop();
			}
			return;
		}
		if (auto &node = g_buttons[index]) node->setValue(held);
	}

	void setAxis(int index, int value)
	{
		if (index < 0 || index >= (int)g_axes.size()) return;
		if (auto &node = g_axes[index]) node->setValue(value);
	}

	int buttonCount(void) { return g_inputs ? g_inputs->buttonCount : 0; }
	int axisCount(void) { return g_inputs ? g_inputs->axisCount : 0; }
	bool buttonActive(int i) { return i >= 0 && i < (int)g_buttons.size() && (bool)g_buttons[i]; }
	bool axisActive(int i) { return i >= 0 && i < (int)g_axes.size() && (bool)g_axes[i]; }

	void frame(void)
	{
		/* an export's copy, read by now (see inFileOrder) */
		if (!g_saveExport.empty()) std::vector<uint8_t>().swap(g_saveExport);
		FenvGuard guard(machineFenv());
		g_inputWasRead = false;
		g_audioSamples = 0;

		g_root->run();
		/* The RDP's work done and in RDRAM at every frame's end, so that what
		 * the CPU finds there never depends on whether a state was taken. */
		if (g_isN64 && !g_softwareRDP) Nintendo64::vulkan.idle();
	}

	void stateSaving(void)
	{
		if (g_isN64 && !g_softwareRDP) Nintendo64::vulkan.stateSaving();
	}

	const uint32_t *video(void) { return g_video; }
	int videoWidth(void) { return g_videoWidth; }
	int videoHeight(void) { return g_videoHeight; }
	void setRenderingEnabled(bool on) { g_rendering = on; }

	const int16_t *audio(void) { return g_audio; }
	int audioSamples(void) { return g_audioSamples; }
	bool inputWasRead(void) { return g_inputWasRead; }

	/* The machine's own refresh, as an exact-as-possible rational. ares hands it
	 * over as a double computed from integers - a pixel clock over dots times
	 * lines - so a continued fraction recovers the original ratio rather than
	 * approximating it: 59.7275Hz comes back as 4194304/70224, not as a
	 * six-decimal-place near miss.
	 *
	 * A machine that never said gets the nominal rate for its region, which is
	 * what the Nintendo 64 does (ares hints a flat 50 or 60 there itself). */
	static void refreshAsRational(int *numerator, int *denominator)
	{
		double rate = g_refreshRate;
		if (!(rate > 20.0 && rate < 130.0))
		{
			/* The machine has not said. A few cannot say in time - see
			 * machines.h - and those declare theirs; the rest fall back to the
			 * nominal rate for their region. */
			int num = g_spec ? (g_pal ? g_spec->refreshPalNum : g_spec->refreshNtscNum) : 0;
			int den = g_spec ? (g_pal ? g_spec->refreshPalDen : g_spec->refreshNtscDen) : 0;
			if (num > 0 && den > 0) { *numerator = num; *denominator = den; return; }
			*numerator = g_pal ? 50 : 60;
			*denominator = 1;
			return;
		}

		/* Continued fractions, stopping at the first convergent that is right to
		 * a part in a billion or when the denominator would stop being sane. */
		/* h(-1)=1, h(-2)=0; k(-1)=0, k(-2)=1 - the standard seeds, and getting
		 * k wrong turns 59.7Hz into 0.98Hz without complaining. */
		int64_t bestNum = 1, bestDen = 0;
		int64_t prevNum = 0, prevDen = 1;
		double value = rate;
		for (int i = 0; i < 32; i++)
		{
			int64_t whole = (int64_t)value;
			int64_t num = whole * bestNum + prevNum;
			int64_t den = whole * bestDen + prevDen;
			if (den > 100000000ll || num > 2000000000ll) break;
			prevNum = bestNum; prevDen = bestDen;
			bestNum = num; bestDen = den;
			double got = (double)bestNum / (double)bestDen;
			double err = got > rate ? got - rate : rate - got;
			if (err < rate * 1e-9) break;
			double frac = value - (double)whole;
			if (frac < 1e-12) break;
			value = 1.0 / frac;
		}
		*numerator = (int)bestNum;
		*denominator = (int)bestDen;
	}

	void declaredRefresh(int *numerator, int *denominator)
	{
		*numerator = g_spec ? (g_pal ? g_spec->refreshPalNum : g_spec->refreshNtscNum) : 0;
		*denominator = g_spec ? (g_pal ? g_spec->refreshPalDen : g_spec->refreshNtscDen) : 0;
	}

	int vsyncNumerator(void) { int n, d; refreshAsRational(&n, &d); return n; }
	int vsyncDenominator(void) { int n, d; refreshAsRational(&n, &d); return d; }

	int memoryDomainCount(void) { return g_domainCount; }
	const char *memoryDomainName(int i) { return (i >= 0 && i < g_domainCount) ? g_domains[i].name : nullptr; }
	uint8_t *memoryDomainData(int i) { return (i >= 0 && i < g_domainCount) ? g_domains[i].data : nullptr; }
	int64_t memoryDomainSize(int i) { return (i >= 0 && i < g_domainCount) ? g_domains[i].size : 0; }
	int memoryDomainWritable(int i) { return (i >= 0 && i < g_domainCount) ? g_domains[i].writable : 0; }

	int busCount(void) { return (int)g_buses.size(); }

	const char *busName(int i)
	{
		if (i < 0 || i >= (int)g_busNames.size()) return nullptr;
		return g_busNames[i].c_str();
	}

	int64_t busSize(int i)
	{
		if (i < 0 || i >= (int)g_buses.size()) return 0;
		return (int64_t)g_buses[i]->size();
	}

	int busWritable(int i) { return (i >= 0 && i < (int)g_buses.size()) ? 1 : 0; }

	int busPeek(int bus, int address)
	{
		if (bus < 0 || bus >= (int)g_buses.size()) return 0;
		return g_buses[bus]->read((u32)address);
	}

	bool busRead(int bus, int64_t address, uint8_t *out, int len)
	{
		if (bus < 0 || bus >= (int)g_buses.size()) return false;
		auto &memory = g_buses[bus];
		for (int k = 0; k < len; k++) out[k] = memory->read((u32)(address + k));
		return true;
	}

	/* every Nintendo 64 block has a bus: the same name, or the cartridge's
	 * memories as "Cartridge SRAM", "Cartridge EEPROM" and "Cartridge Flash" */
	int memoryDomainHidden(int i)
	{
		if (i < 0 || i >= g_domainCount) return 0;
		const std::string name = g_domains[i].name;
		for (const std::string &bus : g_busNames)
			if (bus == name || bus == "Cartridge " + name) return 1;
		return 0;
	}

	void busPoke(int bus, int address, int value)
	{
		if (bus < 0 || bus >= (int)g_buses.size()) return;
		g_buses[bus]->write((u32)address, (u8)value);
	}

	bool captureState(const uint8_t **data, int64_t *size)
	{
		static std::vector<uint8_t> blob;
		if (!g_root) return false;
		FenvGuard guard(machineFenv());
		auto s = g_root->serialize(true);
		if (!s) return false;
		blob.assign(s.data(), s.data() + s.size());
		if (data) *data = blob.data();
		if (size) *size = (int64_t)blob.size();
		return true;
	}

	/* The other half of captureState, for the gate's --rewind-at: ares' own
	 * serializer put back. Only the reference runner uses it - the sandbox has
	 * a savestate of its own, of the whole arena - and it is what tells the two
	 * apart when a machine comes back from a state subtly wrong. */
	bool restoreState(const uint8_t *data, int64_t size)
	{
		if (!g_root || data == nullptr || size <= 0) return false;
		FenvGuard guard(machineFenv());
		serializer s(data, (uint32_t)size);
		return g_root->unserialize(s);
	}

	/* Export Save Data hands back whichever save chip a Nintendo 64 cartridge
	 * has, or a 64DD's disk once a game has written to it (patch 0028): a
	 * 64DD game saves on its disk. The disk comes out whole, in the layout
	 * ares keeps it in (MAME's, 0x435B0C0 bytes), which ares reads back as a
	 * disk, under the name of the disk the project gave. A save chip comes out
	 * as ares itself would write it, and goes back in through the project's
	 * save data (seedSave). The other machines save through mia, which this
	 * core does not let write to a host; their save data is inside the
	 * savestate instead. */
	static bool writtenDisk(void)
	{
		using namespace ares::Nintendo64;
		return dd.node && dd.disk.size && dd.chimeraWritten;
	}

	/* ares holds a Nintendo 64's memories - the save chips and a 64DD's disk
	 * alike - a 32-bit word at a time in the host's byte order, so each word's
	 * bytes are reversed against the file ares reads and writes. An export is
	 * a copy in the file's order, made when it is asked for and let go at the
	 * next frame, so that no savestate carries a 70MB disk it does not need. */
	static const uint8_t *inFileOrder(const void *data, size_t size)
	{
		const uint8_t *d = (const uint8_t *)data;
		size_t n = size & ~(size_t)3;
		g_saveExport.assign(n, 0);
		for (size_t i = 0; i < n; i += 4)
		{
			g_saveExport[i + 0] = d[i + 3];
			g_saveExport[i + 1] = d[i + 2];
			g_saveExport[i + 2] = d[i + 1];
			g_saveExport[i + 3] = d[i + 0];
		}
		return g_saveExport.data();
	}

	const uint8_t *saveData(void)
	{
		if (!g_isN64) return nullptr;
		using namespace ares::Nintendo64;
		if (cartridge.ram.size) return inFileOrder(cartridge.ram.data, cartridge.ram.size);
		if (cartridge.eeprom.size) return inFileOrder(cartridge.eeprom.data, cartridge.eeprom.size);
		if (cartridge.flash.size) return inFileOrder(cartridge.flash.data, cartridge.flash.size);
		if (writtenDisk()) return inFileOrder(dd.disk.data, dd.disk.size);
		return nullptr;
	}

	int64_t saveDataSize(void)
	{
		if (!g_isN64) return 0;
		using namespace ares::Nintendo64;
		if (cartridge.ram.size) return (int64_t)cartridge.ram.size;
		if (cartridge.eeprom.size) return (int64_t)cartridge.eeprom.size;
		if (cartridge.flash.size) return (int64_t)cartridge.flash.size;
		if (writtenDisk()) return (int64_t)(dd.disk.size & ~(size_t)3);
		return 0;
	}

	const char *saveDataName(void)
	{
		if (!g_isN64) return nullptr;
		using namespace ares::Nintendo64;
		if (cartridge.ram.size) return "save.ram";
		if (cartridge.eeprom.size) return "save.eeprom";
		if (cartridge.flash.size) return "save.flash";
		if (writtenDisk())
		{
			static std::string name;
			const std::string &path = g_mediumFile;
			size_t slash = path.find_last_of("/\\");
			name = slash == std::string::npos ? path : path.substr(slash + 1);
			size_t dot = name.find_last_of('.');
			if (dot != std::string::npos && dot > 0) name.resize(dot);
			if (name.empty()) name = "disk";
			name += ".ndd";
			return name.c_str();
		}
		return nullptr;
	}

	bool padReport(int pad, int *x, int *y)
	{
		if (!g_isN64 || pad < 0 || pad > 3) return false;
		ares::Nintendo64::ControllerPort *ports[4] = {
			&ares::Nintendo64::controllerPort1, &ares::Nintendo64::controllerPort2,
			&ares::Nintendo64::controllerPort3, &ares::Nintendo64::controllerPort4,
		};
		auto *device = ports[pad]->device.get();
		if (device == nullptr) return false;
		auto data = device->read();
		if (x) *x = (int8_t)(uint8_t)(data >> 8 & 0xff);
		if (y) *y = (int8_t)(uint8_t)(data >> 0 & 0xff);
		return true;
	}
}
