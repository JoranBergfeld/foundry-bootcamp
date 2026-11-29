# Content pack structure check

From the repository root, run:

```powershell
pwsh -NoProfile -File .\tests\content-pack\check-pack.ps1
```

The check verifies the six challenge pages and their order, links to the lab
guides, required guide headings, the six solution pages, and the
expected Student ZIP layout based on MicroHack's documented content-preparation
rules, including the Lab 01 knowledge files, the Lab 02 participant script,
and the Lab 03 script, datasets, knowledge files and optional workflow. It also
checks for obvious cross-lab guide links and any other walkthrough files, and
that every relative link in `Readme.md`, `labs/`, `challenges/` and
`walkthrough/` resolves to a pack file with exactly the same case. Lab guides
may link only to Student ZIP content, and solution pages never to `challenges/`
or `labautomation/`, which the Coach ZIP leaves out. The
agreed six labs and their order are defined once in `Labs.psd1`, shared by the
check and its tests. It does not import the
pack, inspect an actual ZIP, prove lab independence, run lab code, or validate
provisioning. Verify those separately in MicroHack and in lab-specific tests.

## Solution pages and the Coach ZIP

MicroHack only discovers the pack when `walkthrough/solution-01.md` to
`solution-06.md` exist: a scan without them reports 0 valid hacks. Each page
starts with its title (`# Solution NN: <lab>`) and the pointer line "Follow the
participant lab guide.", which links to `../labs/<lab>/README.md`. Labs without
coach-only material hold exactly those two lines. A lab marked `CoachGuide` in
`Labs.psd1` (Lab 06) adds presenter material below them. The check rejects any
other text in the pointer pages and any other file under `walkthrough/`.

Known limitation: once the pages exist, MicroHack also renders a Preview
Solutions view and generates `download-Coach.zip`. The pack does not configure
`coachZipExclusions`, so the Coach ZIP can contain repository-only files that
are excluded from the Student ZIP. Do not give it to participants.

The check's focused tests use Pester 5 or later:

```powershell
Invoke-Pester .\tests\content-pack
```
