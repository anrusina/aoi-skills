# Test note

Used by `/pre-merge` phase 6: one comment per issue the merge closed, so the
fix can be checked by hand later (a return to the issue, or a build promoted
from one deployment ring to the next). Fill every angle slot; never leave one
in the comment.

```markdown
## How to test

<one sentence: what this issue changed, in plain words>

1. <setup: the build, version or environment, any data or settings needed>
2. <an action: what to run, open or enter>
3. ...

**Expected:** <what the reader sees when everything works: output, screen
state, file contents; one line per Done-when item it checks>

**If it fails:** <what the old behaviour looked like, so a regression is
recognisable>

Merged in #<N>.
```

An issue with nothing to check by hand (a documentation-only change) gets one
line instead, saying so and naming what changed.
