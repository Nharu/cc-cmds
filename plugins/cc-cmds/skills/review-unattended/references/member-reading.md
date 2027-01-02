# How a reviewer reads code

These rules say where to start reading. They never limit what you may read.

1. **Always read these.** Every changed line of your target files with the function or section around it, and the places that call or use what changed. Find those places with `grep` and read each one where it is used.
2. **Start narrow.** Take line numbers from the diff or from `grep -n`, then `Read` with `offset` and `limit` around them. Open a whole file only when it is shorter than about 200 lines or your judgment needs all of it. `git show <commit>:<path>` and `cat` print the whole file, so prefer `Read` on the reviewed tree.
3. **Widen whenever a judgment needs it.** There is no budget. A doubt about a finding, a caller whose contract is unclear, or state set elsewhere is a reason to open more. Never drop a finding, lower its severity or skip a check of your role to read less.
4. **Do not open again what you already hold.** A range you read in this dispatch is still in your conversation, so open only the lines you lack. Open it again when the file changed or a compaction removed it.
5. **When your prompt names earlier witnesses of your role, start from them.** Their findings, their `## Re-entry notes` and the `path:line` places your peers cite say where to look. Open those ranges, not the files from the first line. Changed lines and callers your role has not read yet still fall under rule 1.
