# Generated artifacts

## Docs checks

- The output paths AGENTS.md names as generated are build output: raise no
  doc-comment, diagram or spec-tag findings inside them.
- A doc that names an output path or the regenerate command, where AGENTS.md
  no longer lists it, is **Stale**.

## Fix comments

- Never edit a file under the output paths AGENTS.md names as generated; fix
  the comment in its source.
- When a fix touches a source that feeds a committed output, run the
  regenerate command from AGENTS.md's build section and leave the regenerated
  outputs beside the source change. Say in the summary which outputs changed.
