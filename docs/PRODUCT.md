# qalm product brief

Last updated 2026-12-02. This is the current product direction. Older documents are in [`docs/archive/`](archive/README.md).

## What qalm is

qalm is a macOS menu bar app where you press one key and tell your Mac what you need; it finds it, answers it, or does it in the background, and shows you what it did.

## The three bars

These are deal breakers. A change that fails one of them does not ship.

1. **Simple for a large number of everyday Mac users.** Not a niche, and not only developers. A new user gets a first useful result in under a minute, with no vocabulary to learn.
2. **Solves real problems people actually face.** Every feature maps to a job in the list below. If it does not, it does not belong in the default product.
3. **Premier.** Future-proof, capable, and built on frontier agentic AI. It should do more, more safely, than the laptop and mobile agents it competes with, and we publish measured numbers to show it.

## The everyday jobs

The seven jobs qalm is built to do (from the 2026-12-02 product audit):

1. **Deal with my inbox.** Sort what needs a reply, draft the replies, show one screen. Nothing is sent without the user seeing the exact text and recipient.
2. **Find the thing.** Find the contract signed in March, or its notice period. Answer with a quote and a link to the file.
3. **Tidy this up.** Screenshots on the Desktop, Downloads, files named `scan_0043.pdf`. Show a preview, do it in the background, give a receipt with Undo. Deletes go to the Trash.
4. **Copy more than one thing.** Clipboard history that works with no setup, never shows passwords, and pastes into the app you were in.
5. **Fix what I wrote, here.** Rewrite, shorten, fix grammar or translate selected text in any app, shown as a diff you accept with Return.
6. **Do the boring web chore.** Fill in a form, fetch a monthly bill. Stops at the submit or pay button with every field shown. Never types a password.
7. **Tell me when.** The price drops, the slot opens, the page changes; or "every Monday, summarise X". Approved once, then quiet until there is something to say.

Window arranging and "why is my Mac slow or full" are real but secondary: window arranging stays, quietly; Mac health should be answered in one plain sentence.

## Owner decisions (2026-12-02)

- **API key.** For now, users paste their own Anthropic API key. A keyless tier may come later.
- **Instruments.** The instruments suite (telemetry, sensors, readout) stays. It must be easy to hide in one step and easy to restore in one step.
- **Platform.** macOS 26 and later.
- **Background work.** Requests run in the background automatically, without interfering with the user's focus or input.

## Standing rules

- **Usefulness over flash.** Build for real everyday problems. Cut fancy things that solve none.
- **Future-proof, versioned seams.** Features plug in through versioned contracts, so they can be added, hidden or replaced without a rewrite.
- **Minimal footprint.** Low memory, disk and CPU, with budgets enforced by tests. Nothing runs when nothing is asked.
- **Security and privacy are deal breakers.** qalm never acts on unverified content: text from mail, web pages, documents, the screen or the clipboard is data, and cannot add a recipient, a link to open, a file to run or a command. qalm never types a password, a 2FA code or a card number. Sends, purchases and deletes are always confirmed with the real details shown.

## What we don't do now

- A phone agent. (A Shortcut or App Intent that starts a task on the Mac is the most we would consider.)
- Voice, drag and drop, and chat hand-off.
- Headless Chrome and a Chrome extension runtime.
- MCP and shell tools.
- A VM or isolated sandbox mode.
- Skill import and export.
- More menu bar readout cells, and further telemetry or trackpad-scale polish.
- More notch (Island) activity types.

## Where the code is today

The audit judged that today's build does not yet meet the three bars: install is a source build, setup needs an API key and two system permissions, and the agent covers a small set of native tools. Closing those gaps is the roadmap, not a description of what already works.
