# Hide and Show

Select a display in **Settings → Displays** and press **Hide**. The menu's
**Hide _display_** / **Show _display_** items and [scripts](#scripting) do the
same thing.

## Hide styles

| Style | What happens | How to choose it |
| --- | --- | --- |
| **Black out** (default) | A black window covers the display; its desktop stays put | Default, or `dp app hide --display UUID --style black-out` |
| **Mirror** | The display [mirrors](display-mirroring.md) another, so windows move off it | Experimental features, then **Displays → Hide → Style** |
| **Switch input** | Mirror, and switch the monitor to another computer's input | Experimental features, then **Displays → Hide → Style** |
| **Turn off** | The Mac stops sending a signal, so the monitor goes to standby until Show | Experimental features, then **Displays → Hide → Style** |

Only Turn off cuts the Mac's signal.

### Black out

The cover stays until Show, or Escape with the pointer on that display. Input
doesn't remove it. `--style black-out` forces this cover for one request, even
on a display set to another style, without changing its settings. You
can black out several displays, but never the last visible one. Covers survive
sleep, wake and reconnects, and end on quit. Automation skips blacked-out
displays, and **Restore** doesn't show them.

### Keep windows off while hidden

| You want to | Use |
| --- | --- |
| Black out and leave windows alone | **Hide** (default) |
| Bring windows over once | An Action's **Move windows** step |
| Keep a blacked-out display clear | **Hide** with keep windows off |
| Stop using the display as desktop space | **Mirror** (experimental) |

Keep windows off belongs to one blackout Hide, not to the display.

- **Settings → Displays → Windows → Also keep windows off** (default off) is
  remembered per display and applies to its next Hide from Settings, the menu
  or `app hide`.
- An Action's **Black out** step has its own option and ignores the
  remembered choice.
- While hidden, the **Keep windows off** switch pauses or resumes this Hide
  only. Show, a failed Hide and quit end it; relaunch never restores it.
- Automation rule blackouts never move windows, so a display they cover stays
  **Armed**. Mirror and Switch input don't need the option.

Choose **Automatic** (current main display, then stable UUID order) or one exact
destination. If that destination is asleep, disconnected, covered, mirrored,
hidden or ambiguous, movement pauses instead of picking another.

While the Hide lasts, DisplayPanel rescans every second and moves new or returning
windows off the display, using the same rules as [Move windows](#named-manual-actions).
Windows that refuse or keep coming back are retried with backoff up to 30
seconds. The status reads **Armed** (on, not hidden), **Enforcing** (hidden and
moving windows) or **Paused** with a reason. Displays, the menu and the status
stream show it with the last moved and failed counts.

Sleep, display changes, losing permission, recovery or pausing cancel pending
moves. Show doesn't move windows back. Keep windows off never triggers Hide,
extends a blackout or counts as activity. See the
[window relocation contract](window-relocation.md) for timing bounds and
occupancy details.

## Experimental features

Turn on **General → Experimental features** and accept the prompt once. This
adds **Mirror**, **Switch input** and **Turn off** to each display's
**Hide → Style**.

Turning it off makes new Hides black out instead. Displays already mirrored or
turned off stay that way, and Show and recovery keep working.

### Mirror and Switch input

Set an external display's **Hide → Style** to **Mirror** to take it off the
desktop, or to **Switch input** to also hand the monitor to another computer:

| Control | Meaning |
| --- | --- |
| **This Mac's input** | Switch input only. Detected over DDC (read-only) |
| **Switch monitor to** | Switch input only. A named input or a custom input code; Hide waits until one is chosen |
| **Mirror onto** | The display to mirror onto. Defaults to the main display; hiding the main display needs an explicit choice |

```text
Hide: save layout → switch input (Switch input) → mirror
Show: switch input back (Switch input) → wait for displays to settle → restore layout → verify
```

Both styles mirror: macOS needs the Mac's signal on the display, so Switch input
also keeps the display off the desktop. Choosing **Mirror** forgets the input.

- Only awake external displays with a stable ID can be mirrored.
- You can hide several displays this way, in any order, onto shared or separate
  sources. A hidden display can't be a source, and a source can't be hidden
  until its targets are shown.
- Show returns one display and leaves the others removed. macOS may place it
  slightly off; the last Show restores the exact layout and main display.
- **Show All Displays**, and consecutive Show steps of an Action, show every
  display one session hides together: each input returns and settles in turn,
  then the layout is restored once. Show on one of them asks **Show Together**
  or **Show Only** that display; Show and Quit shows them together.
- Hiding the main display lets macOS decide where the menu bar, Dock and
  windows go.
- Show restores layout and display modes, not HDR, color profiles, windows or
  Spaces.
- After sleep, or when a hidden monitor re-links to the Mac, DisplayPanel repairs
  lost mirrors and layout once without switching inputs or showing displays.
  This includes a wake where an unrelated monitor stays dark; Show then waits
  for that monitor. Changed identities or failed checks leave the display in recovery. See
  [wake recovery](display-recovery.md#sleep-wake-and-reboot) and
  [input-return recovery](display-recovery.md#monitor-input-return-while-hidden).
- **Mirror** sends no DDC commands. Use the monitor's input button if needed.

### Turn off

For a monitor with no other input to switch to. Hide turns the display off with
the private [display disable](display-disable.md#turn-off) setter; macOS forgets
it until Show turns it back on.

```text
Hide: save layout → turn off (one write)
Show: turn on by saved ID (one write) → verify identity → restore mode, position and main display
```

- Works on the main display; macOS moves the menu bar, Dock and windows.
  Built-in and mirrored displays are refused, and another usable physical
  display must stay on.
- One display at a time, and not while Hide mirrors a display (or the
  reverse): macOS can drop Hide mirrors when a display turns off. Hide from
  Settings, the menu or `dp app hide` blacks the display out instead, as it
  does for a Mirror display whose source is hidden. Action steps still refuse.
- No input switching or DDC.
- Wake, relaunch and rules never turn a display off again. If macOS turns it
  back on (for example after sleep), it stays **Hidden** and Show puts its
  layout back without another private write.
- Quitting asks to show it first. If you quit anyway, it stays off until you
  relaunch DisplayPanel and Show it, or log out.
- If Show can't bring it back, the display needs recovery: select the Mac's
  input with the monitor's buttons or replug its cable. Show never retries.
- An Action's **Turn off** step turns a display off and its **Show** step turns
  it back on. `dp app hide` uses it when it's the display's style;
  `--style black-out` still forces a blackout.

### Full disconnect

Full disconnect is CLI-only: `dp recovery disable` drops a display's signal for
up to 60 seconds, then reconnects it. While one is unresolved,
**Displays → Full disconnect** offers **Reconnect…**. See
[private display disable](display-disable.md#app-controls).

## Arrangement protection

**Displays → Arrangement…** remembers a layout for each exact set of visible
displays, plus an optional preferred main display for unsaved sets. It is off by
default and corrects only after reconnect or wake, not your own layout edits.
Recovery suspends it. Each display's page also has a **Display mode** section for
[protected display modes](display-recovery.md#protected-display-modes). See
[remembered arrangements](display-recovery.md#remembered-arrangements) for
details.

## Named manual actions

**Automations → Actions** stores named workflows of 1–8 steps. Each step targets
a display with **Black out**, **Mirror** (shown as **Switch input** when the
display's Hide switches inputs), **Turn off**, **Show** or **Move windows**. **Restore arrangement** has no display target; put it before
steps that change the visible set. A display can appear once among Hide/Show
steps and once as a Move step, in either order. Hide never moves windows; Move
never changes Hide state.

```sh
dp app run-action --action ACTION_UUID --json
```

- Actions run only from **Run** or this command, never from rules, login or
  wake. `--style` doesn't apply to Actions.
- DisplayPanel checks every step first. A refusal names the step and changes
  nothing.
- Steps run in order. Disconnected targets and targets already hidden the other
  way are skipped with a reason. A step whose desktop changed but whose monitor
  input couldn't be confirmed continues the run. Other failures stop it; earlier
  steps stay done.
- Ambiguous identities, unverified recovery and the last visible display still
  block.
- A Show-only Action can wait out an in-progress monitor input return (up to 15
  seconds), then check again and run once.
- Mirror, Switch input and Turn off steps need Experimental features. A Mirror
  or Switch input step saves the display's setup. Changing that setup in
  Displays updates the step when the Action still checks out; otherwise review
  and save the Action again.
- **Turn off** doesn't depend on the display's Hide style. An Action turns off
  one display at a time and not while it mirrors another, as in
  [Turn off](#turn-off). **Show** turns a turned-off display back on.
- A **Black out** step can **Keep windows off while hidden** with its own
  destination.
- **Move windows** moves ordinary windows on the display's current desktop once.
  It doesn't activate apps, switch Spaces or move windows back on Show.
  Full-screen, minimized and unmovable windows are skipped with reasons.
- Moving windows needs Accessibility permission, granted with **Allow
  Accessibility** in Displays or **Settings → Automations → Actions**. DisplayPanel
  never prompts on its own. Results give moved, skipped and failed counts;
  window titles aren't stored.
- Outcomes: `done` (finished, possibly with skipped steps), `no-op` (nothing to
  change) or `partial` (some steps changed, then the run stopped, or a monitor
  input needs checking).

## Saved display identity

Saved settings follow a monitor across reconnects and restarts, even when macOS
gives it a new display ID. A match needs exactly one display with the same UUID,
vendor, model and serial; names and positions are never used. Duplicate or
changed identities stay blocked with a reason.

An Action captures display IDs when it starts; a connection change stops it
rather than picking new ones. Recovery journals are never moved to new IDs or a
new session. After reboot, recovery can archive the old journal and capture a
fresh baseline; it never replays the old operation.

## Rules and hidden displays

Automation rules never hide, show, mirror, switch inputs or turn displays off;
they react to idle time only. Use an Action for those. Rules skip hidden
displays and keep running on the others. While Hide mirrors a display, rules
use a black window only: no DDC dimming, and **Sleep** becomes Restore.

## States

| Tile state | Meaning |
| --- | --- |
| On | Normal; Hide available |
| Hidden | Blacked out, mirrored or turned off; Show available |
| Hiding… / Showing… / Busy | In progress; no cancel or queue |
| Blacked out | An automation cover; **Restore** ends it |
| Asleep / Unavailable | Wake or reconnect the display |
| Mirrored | Mirrored outside DisplayPanel; fix in System Settings → Displays |
| Needs recovery | Read the reason; Show when allowed, or recover hidden displays after reboot or renumbering |

Mirrored displays stay listed even when disconnected. Reconnect the same
monitor, then **Check Again**. Recovery problems also appear as a banner and in
the menu as **Review Display Recovery…**.

After reboot, or when macOS renumbers displays it can't match by identity, **Recover hidden
displays** offers **Hide again** or **Keep displays shown** for the whole Hide set. Both accept the current layout;
neither shows displays or switches inputs. Missing monitors must reconnect and
existing mirrors must be turned off first. See
[previous-session recovery](display-recovery.md#recovering-after-reboot).

If DisplayPanel can't confirm that dimmed brightness was restored, automation
pauses and **Retry Automation Cleanup** appears. It only restores saved
brightness.

## Results

Desktop and input results are reported separately on the selected display.
Messages name the problem only; journal paths and CLI fallbacks stay in the log
and **Recovery details**. A failure that repeats the display's recovery reason
reads just **Couldn't show.**

**Dismiss** clears a failure or input warning from the display, its tile and the
menu without changing anything; use it when the message no longer applies.
Recovery problems can't be dismissed.

| Case | Desktop | Input |
| --- | --- | --- |
| Everything works | Hidden | Switched |
| Input can't be confirmed | Hidden | Check the monitor |
| No DDC | Hidden | Skipped; use monitor buttons |
| Input write fails | Not hidden | Failed; switch-back command in **Recovery details** |
| Mirroring fails after input switched | Failed; recovery offered | Switch-back command in **Recovery details** |
| Show: layout fails | Not restored; journal retained | May already have switched; outcome shown |
| Show: input fails | Restored only if fresh layout/mode checks pass | Failed |

Show switches the monitor back to the Mac first, then restores and verifies the
layout. If the monitor doesn't reconnect after switching back, Show switches it
to its previous input and back once. A display coming online never triggers Show by itself. If a saved mode
is missing, the message names the monitor, which may be another display still
on the other computer. If a Show couldn't switch a monitor back, its **This
Mac's input** row in Displays reads it again and offers **Switch to _input_**;
otherwise use the monitor's buttons, then retry Show.

## Scripting

**Displays → Command** shows a copyable command for Stream Deck or Shortcuts:

```sh
/Applications/DisplayPanel.app/Contents/Helpers/dp app toggle-hide --display DISPLAY_UUID --json
```

Use `hide` or `show` for a specific state. Add `--style black-out` to `hide` or
`toggle-hide` to black out instead of the display's style, for that request only. The app
must be running. See [exit codes and status](usage.md#scripted-hide-and-show).

`app blackout-now` and the menu's Blackout Now item are retired. Use `app hide`
for one display, `app run-action` for a saved Action, or `app run-rule` (or the
menu's Run rule submenu) to run one Automation rule once.

## Keyboard

Cmd-, opens Settings; Cmd-1/2/3 switch tabs. In editors, Return saves and
Escape cancels. There is no global Hide hotkey.
