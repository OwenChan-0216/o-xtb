# Command line

The command-line reference on this site is **generated from the program
itself**.  There is no hand-written option table: the reference is built from
the option table that `oxtb --help --all` prints, which lives in `src/xhelp.f90`, so
the pages are the program's own table.  An option that exists but does nothing
yet says so on its page (`--siman`, `--gmd`, `--lvib-odlr`).

Generate it after a source change:

```bash
python docs/docs-site/tools/gen_cli_reference.py
```

The generator reuses the extraction rules of the `--help` coverage gate
(`test/unit/landscape_help_check.py`), so the documented and the implemented
spelling sets are compared with one rule.  `--check` writes nothing and exits
non-zero when the files on disk differ from what the current source would
produce; the site gate (`docs/docs-site/tools/check_site.py`) and CI use it.

## How the reference is organised

The option table is grouped into 17 categories, one page each; the grouped
index is printed by `oxtb --help --all` and a single category by
`oxtb --help <CATEGORY>` (for example `oxtb --help saddle`).  The same category
keys are the page names:

**[Open the generated reference](../cli/index.md)** - it lists every option, its
argument placeholders and its full help text, grouped by category.

For [capabilities and limits](capabilities.md), check the method and task together.
On the terminal, start with the flag you would use for the calculation:

```bash
oxtb --help --lirc-method          # the full text of one option
oxtb --help irc                    # one whole category
oxtb --help                        # concise overview
oxtb --help --opt                  # optimization guide
oxtb --help --lts neb              # just the NEB method
oxtb --help --methods              # choosing a calculator
oxtb --help --periodic             # periodic systems
oxtb --help --all                  # the grouped index of all 17 categories
```

!!! note "Generated pages are not committed"
    `docs/docs-site/docs/cli/` is generated output and is not tracked by git;
    the single source of truth is `src/xhelp.f90`.  Run the generator before a
    local build, exactly as the CI job does.
