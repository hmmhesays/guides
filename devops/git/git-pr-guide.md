# Forking and pull request guide

How to fork a GitHub project, send changes back to it, and run those changes
yourself before they're merged. Use it the same way for every project.

- **Command line** for all Git work. **GitHub website** for forking and opening PRs.
- Forks live under your personal GitHub account.
- Examples use target branch `1.0` and a change called `fetch-timeout`.
  Replace `YOU`, `ORG` and `PROJECT` with real names.
- **The project's own rules always win** over this guide.
- For the whole process on one page, see the [process diagram](#addendum-process-diagram).

## Words used in this guide

| Term | Meaning |
|---|---|
| **Repository** (repo) | A project's files together with their full history |
| **Fork** | Your own copy of a project on GitHub |
| **Clone** | A copy of a repository on your computer |
| **Remote** | A saved name and address for a repository elsewhere |
| `origin` | The remote for your fork |
| `upstream` | The remote for the main project |
| **Branch** | A separate line of work |
| **Tracking branch** | The remote branch a local branch is linked to for push and pull |
| **Commit** | A saved set of changes, with a message |
| `HEAD` | The commit you're working on now |
| **Tag** | A fixed name for one commit, used here to mark releases |
| **Merge** | Combine another branch's work into the current one |
| **Rebase** | Replay your commits on top of a newer starting point |
| **Cherry-pick** | Copy chosen commits onto the current branch |
| **Pull request** (PR) | A request on GitHub for a project to accept your changes |

## Options used in this guide

| Option | What it does |
|---|---|
| `switch -c <name>` | Creates a branch and moves to it |
| `switch -C <name>` | Same, but **resets the branch if it exists**, dropping commits only it had |
| `switch --detach` | Views a commit without being on any branch |
| `--no-track` | Stops Git linking the new branch to the remote branch it started from (see [section 4](#4-start-a-change)) |
| `push -u` | Pushes and links the branch, so later a plain `git push` works |
| `--force-with-lease` | Overwrites the branch on the remote, unless it has changes you haven't fetched |
| `--delete` (push) | Deletes a branch on the remote |
| `branch -D` | Deletes a local branch, even if it isn't merged |
| `-v`, `-vv` | Shows more detail |
| `set-url --push` | Changes only the address used for pushing |
| `--no-ff` | Always makes a merge commit, so each merged branch stays visible |
| `--no-edit` | Accepts the default commit message without opening an editor |
| `--oneline` | Shows one line per commit |
| `--first-parent` | Lists the merges themselves, not every commit inside them |
| `diff --check` | Looks for whitespace errors and leftover conflict markers |
| `cherry-pick -x` | Notes the original commit ID in the new commit message |
| `tag -a` | Makes an annotated tag, which records who, when and a message |
| `tag -l <pattern>` | Lists tags that match the pattern |
| `--sort=-creatordate` | Sorts newest first |
| `show --no-patch` | Shows the details without the file changes |
| `rev-parse --short` | Prints a commit's short ID |
| `A..B` | In `log` and `cherry-pick`: commits in B that aren't in A |
| `A...B` | In `diff`: what B changed since it split from A |

## How it fits together

```
upstream/1.0 ──> fix/1.0-fetch-timeout ──> team review ──┬──> PR to the main project
                                                         └──> staging/1.0 ──> prod/1.0-2026.12.24 (tag)
```

You never merge into the main project. You open a PR and its maintainers merge it.
Staging and production exist only in your fork, for the code you run.

### The rules that matter most

1. Start every PR branch from `upstream/<target-branch>`, freshly fetched.
2. One change per branch, one target branch per PR.
3. Never open a PR to the main project from `staging/`, `hotfix/` or `site/`.
4. Never commit to your fork's copies of the project's branches.
5. Deploy only from a `prod/` tag, and never move or reuse a tag.
6. Never push secrets. A fork of a public project is public.
7. Nothing reaches staging or production without [team review](#7-team-review-inside-your-fork).

## Names

### Branches

**Format:** `<type>/<target-branch>-<short-description>`

| Type | Use for | Example | PR to main project? |
|---|---|---|---|
| `fix` | Bug fixes | `fix/1.0-fetch-timeout` | Yes |
| `feat` | New features | `feat/1.1-retry-option` | Yes |
| `docs` | Documentation only | `docs/1.0-install-steps` | Yes |
| `build` | Build system, packaging, dependencies | `build/1.0-compiler-upgrade` | Yes |
| `refactor` | Restructuring, same behavior | `refactor/1.0-config-loader` | Yes |
| `test` | Tests only | `test/1.0-fetch-handler` | Yes |
| `site` | Changes only you need | `site/1.0-default-paths` | **Never** |
| `hotfix` | Temporary, for an urgent release | `hotfix/1.0-fetch-timeout` | **Never** |
| `staging` | Everything combined, for testing | `staging/1.0` (no description) | **Never** |

- Lowercase, hyphens between words, about 2 to 5 words of description.
- Always include the target branch, even when it's the default.
- With an issue number: `fix/1.0-123-fetch-timeout`.
- Same change on several branches: change only the target, as in
  `fix/1.0-fetch-timeout` and `fix/1.1-fetch-timeout`.

### Production tags

**Format:** `prod/<target-branch>-<YYYY.MM.DD>`, then `.1`, `.2` and so on for further
releases the same day: `prod/1.0-2026.12.24`, `prod/1.0-2026.12.24.1`.

## 1. Check the project first

Before writing any code:

- [ ] Read `CONTRIBUTING`, the README and any PR template (often in `.github/`).
- [ ] Search open **and closed** issues and PRs for the same change.
- [ ] Find out which branch changes should target. **Don't assume it's the default.**
      Some projects want fixes on the main branch first, then backported.
- [ ] Check whether it requires a contributor agreement (CLA) or sign-off
      (`git commit -s`, which adds a `Signed-off-by` line).
- [ ] Look at recent merged commits for the message style.
- [ ] For a large change, open an issue and agree the approach first.
- [ ] Fill in a [project profile](#project-profile).

**Security problems are different.** Don't open a public issue or PR, or push the fix to
a public fork. Follow the project's `SECURITY` file or contact its maintainers privately.

## 2. Fork and clone (once per project)

1. On the project's GitHub page, click **Fork** and choose your personal account.
2. **Uncheck "Copy the default branch only"** so you get every branch.
3. Click **Create fork**, then clone it:

```bash
# Download your fork into a new folder. Git names this remote "origin"
git clone git@github.com:YOU/PROJECT.git

# Move into the new folder
cd PROJECT
```

4. **Check whether an upstream already exists:**

```bash
# List every remote (saved repository address) with its fetch and push URLs
git remote -v
```

A fresh clone normally shows only `origin`. What you see tells you what to do:

| Result | What to do |
|---|---|
| No `upstream` lines | Add it (step 5) |
| `upstream` points to `ORG/PROJECT` | Skip the `git remote add` command |
| `upstream` points somewhere else | Fix it with `git remote set-url upstream <URL>` |

5. **Add the main project as upstream:**

```bash
# Save the main project's address under the name "upstream"
git remote add upstream https://github.com/ORG/PROJECT.git

# Replace only the push address, so an accidental push to upstream fails
git remote set-url --push upstream DISABLED

# Download upstream's latest branches and commits. Your files don't change
git fetch upstream

# Confirm: origin is your fork; upstream fetches from ORG and pushes to DISABLED
git remote -v
```

If you use HTTPS rather than SSH with GitHub, clone `https://github.com/YOU/PROJECT.git`
instead.

**Checking a branch's upstream.** Git also uses "upstream" for the remote branch that a
local branch tracks, which is a different thing:

```bash
# List local branches; the name in [brackets] is the branch each one tracks
git branch -vv
```

A branch with no brackets tracks nothing yet. A new PR branch starts that way, and
`git push -u` sets the tracking.

## 3. Set up the clone (once per clone)

```bash
# Set the name recorded on your commits (this clone only)
git config user.name "Your Name"

# Set the email recorded on your commits
git config user.email "you@example.com"

# Remember how you resolve conflicts and reuse it when staging is rebuilt
git config rerere.enabled true
```

The email appears publicly in every commit. Use one that's added to your GitHub account,
or the private `noreply` address from GitHub's email settings.

## 4. Start a change

```bash
# Download the main project's latest branches and commits
git fetch upstream

# Create your branch from upstream's 1.0 and move to it
git switch --no-track -c fix/1.0-fetch-timeout upstream/1.0
```

**Why `--no-track`?** When you create a branch from a remote branch such as
`upstream/1.0`, Git normally links the two automatically. `--no-track` stops that.
Without it:

- `git status` compares your work with `upstream/1.0`, not with the copy in your fork.
- `git pull` brings new `upstream/1.0` commits into your branch, when you may not expect it.
- `git push` fails under Git's default settings, because `fix/1.0-fetch-timeout` and
  `1.0` have different names. With some settings changed, it would try to push to `1.0`
  instead.

Your first `git push -u origin fix/1.0-fetch-timeout` then links the branch to your fork,
which is what you want.

Don't start from your fork's `1.0`, which may be out of date, or from staging, which
contains your other work.

## 5. Commit

```bash
# Show which files you changed or added
git status

# Show the changes you haven't staged yet (new files aren't included)
git diff

# Stage a file: choose it for the next commit (repeat for each file)
git add path/to/file

# Save the staged changes as a commit; opens an editor for the message
git commit
```

Use `git commit -s` instead if the project requires sign-off.

- One logical change per commit. Keep formatting and cleanup out of a bug fix.
- Follow the project's message style. If it has none, use:

```
Fix fetch handler timeout on slow nodes

The handler gave up before a busy node could reply, so calls failed
under load. Wait for the configured timeout instead.
```

- **Subject:** starts with a verb ("Fix", "Add"), about 50 characters, no full stop.
- **Body:** what was wrong and why this fixes it, wrapped at about 72 characters.

## 6. Test and self-review

```bash
# Get the latest upstream, so the comparisons are current
git fetch upstream

# List the commits your branch adds; only yours should appear
git log --oneline upstream/1.0..HEAD

# Check for whitespace errors; prints nothing if clean
git diff --check upstream/1.0...HEAD

# Show everything your branch changes; read every line
git diff upstream/1.0...HEAD
```

- [ ] It builds, and the project's tests pass.
- [ ] You tested the change itself, and noted how and on what versions.
- [ ] No unrelated edits, debug output or commented-out code.
- [ ] No passwords, cookies, keys, internal hostnames or IP addresses.
- [ ] Documentation is updated if behavior changed.

## 7. Team review (inside your fork)

Your team reviews every change **before** it goes to the main project or into anything
you run. It uses a **review-only PR** inside your fork, which is never merged.

```bash
# Upload your branch to your fork and link the local branch to it
git push -u origin fix/1.0-fetch-timeout

# Download the latest upstream
git fetch upstream

# Update your fork's 1.0, so the review shows only your changes
git push origin refs/remotes/upstream/1.0:refs/heads/1.0
```

Instead of the last two commands, you can select `1.0` in your fork on GitHub, then use
**Sync fork** and **Update branch**. If either method reports commits that upstream
doesn't have, stop: something was committed to `1.0` by mistake.

1. On GitHub, open a new pull request from your fork.
2. **Set the base to your fork:** `YOU/PROJECT`, branch `1.0`. GitHub tends to preselect
   the main project, so change it.
3. **Set the compare side:** `fix/1.0-fetch-timeout`.
4. Start the title with `Review only:` and ask a teammate to review it.
5. Make any requested changes on the same branch, then push. The PR updates itself.
6. When approved, **close it without merging**. Comment with who approved it and the
   commit they reviewed:

```bash
# Print the short ID of the branch's latest commit
git rev-parse --short fix/1.0-fetch-timeout
```

- **The author doesn't approve their own change, unless they're working alone.** In that
  case, review your own diff in the PR and say so in the closing comment. Once the team
  joins, a second approver is required.
- **New commits need another review** before they're deployed, including changes the
  main project asks for. Reopen the PR or open a new one.
- **`site/` changes are reviewed the same way,** then go to staging. They never get a PR
  to the main project.
- Reviewers need access to your fork to formally review. Anything in a public fork's PR
  is visible to everyone.

## 8. Open the PR to the main project

After team review, open your fork on GitHub and click **Compare & pull request**, or
**Contribute** then **Open pull request** with your branch selected.

1. **Set the base:** repository `ORG/PROJECT`, branch `1.0`. GitHub usually preselects
   the default branch, so check this every time.
2. **Set the compare side:** repository `YOU/PROJECT`, branch `fix/1.0-fetch-timeout`.
3. **Check the commit list and files.** Commits you don't recognize usually mean the
   wrong base.
4. **Write the title** like a commit subject.
5. **Fill in the description** from the project's template, or the one below.
6. Leave **Allow edits by maintainers** checked.
7. Click **Create pull request**, or choose **Create draft pull request** if it isn't
   ready for review.

### PR description

```markdown
## Problem
What goes wrong, and when.

## Change
What this does and why this approach.

## Testing
How it was tested, on which versions and OS, and the result.

## Related
Issue: #123
Same change for other branches: #456

## Notes for reviewers
Compatibility, configuration or upgrade effects. Write "None" if there are none.
```

`Fixes #123` closes the issue automatically **only when the PR targets the project's
default branch**. For other branches, link the issue as above.

## 9. Handle the main project's review

- Reply to every comment, either with what you changed or why you'd rather not.
- Be brief, polite and factual. Maintainers are often volunteers.
- Push fixes to the same branch and the PR updates itself.
- Add new commits during review so changes are easy to see. Squash only if asked.
- If there's no response, one polite follow-up after a week or two is reasonable.

If the project asks for a rebase, or the PR has conflicts:

```bash
# Download the latest upstream
git fetch upstream

# Move to your PR branch
git switch fix/1.0-fetch-timeout

# Replay your commits on top of the latest 1.0
git rebase upstream/1.0

# Update the branch on your fork; needed because rebase rewrites commits
git push --force-with-lease
```

Use `--force-with-lease`, never plain `--force`: it refuses to overwrite commits on
GitHub that you haven't fetched.

**If this change is already in production,** production still has the old version. Get
team review of the new commits, then rebuild staging, test and tag a new release.

## 10. Send the same change to several branches

Open **one PR per target branch**. Finish the first branch, then copy its commits:

```bash
# Download the latest upstream
git fetch upstream

# Create a second branch from the other target branch
git switch --no-track -c fix/1.1-fetch-timeout upstream/1.1

# Copy the commits from your first branch onto this one
git cherry-pick -x upstream/1.0..fix/1.0-fetch-timeout

# Upload the new branch to your fork
git push -u origin fix/1.1-fetch-timeout
```

Each branch then goes through [team review](#7-team-review-inside-your-fork), using that
branch's version as the base, before its PR to the main project.

- `-x` records the original commit in the message. Leave it out if the project
  doesn't want that line.
- Do this **before** the first PR is merged. Afterwards the range may be empty; use the
  merged commit's ID instead: `git cherry-pick -x <commit>`.
- Test on each branch. A clean cherry-pick doesn't prove it works there.
- Link the PRs to each other.

## 11. Staging: combine and test

Staging is the main project's branch plus all of your changes that aren't in it yet.
**It's rebuilt from scratch each time,** so never commit work directly to it.
Only merge changes that have passed team review.

```bash
# Download the latest upstream
git fetch upstream

# Download the latest from your fork
git fetch origin

# Start staging again from upstream's 1.0, replacing the old staging branch
git switch --no-track -C staging/1.0 upstream/1.0

# Add a change to staging (repeat for each one)
git merge --no-ff --no-edit fix/1.0-fetch-timeout

# Add your own site-only changes last
git merge --no-ff --no-edit site/1.0-default-paths

# Upload staging to your fork, replacing the old copy
git push --force-with-lease origin staging/1.0
```

See what it contains:

```bash
# List what staging adds on top of upstream, one line per merge
git log --oneline --first-parent upstream/1.0..staging/1.0
```

- **Rebuild when** a change is added or updated, a PR is merged, or you want newer
  upstream code.
- **Once a PR is merged,** leave its branch out. Upstream now provides the change.
- **If two changes conflict,** resolve it in the staging merge. Don't merge one PR branch
  into the other.
- **If a PR is rejected,** drop the change, or rename the branch to `site/...` and
  maintain it yourself.

## 12. Production: tag and deploy

When staging has passed testing:

```bash
# Move to the tested staging branch
git switch staging/1.0

# Tag this exact commit as a release; opens an editor for the message
git tag -a prod/1.0-2026.12.24

# Upload the tag to your fork (a normal push doesn't send it)
git push origin prod/1.0-2026.12.24
```

List everything included, so you know later what can be dropped:

```
Production release for 1.0

Upstream: 1.0 at <commit>
Included:
- fix/1.0-fetch-timeout (PR #456)
- site/1.0-default-paths (site only)
Tested: <what, where, result>
```

To find the upstream commit for the message, run this before fetching again:

```bash
# Print the short ID of the upstream commit that staging was built from
git rev-parse --short upstream/1.0
```

```bash
# List the 1.0 releases, newest first
git tag -l 'prod/1.0-*' --sort=-creatordate

# Show who made a release, when, and what's in it
git show --no-patch prod/1.0-2026.12.24
```

**To roll back,** deploy the previous tag. **If a release is bad,** make a new tag; never
move or delete the old one.

## 13. Urgent fixes

Rebuilding staging also brings in new upstream code. For an urgent fix, add only that fix
to what's already running.

```bash
# 1. Make the fix on a normal PR branch

# Download the latest upstream
git fetch upstream

# Create the fix branch from upstream's 1.0
git switch --no-track -c fix/1.0-fetch-timeout upstream/1.0

# Edit the files, then stage and commit them
git add path/to/file
git commit

# Upload the branch
git push -u origin fix/1.0-fetch-timeout

# Stop here for team review (step 7). The PR to the main project can be
# opened first if it is urgent, but nothing goes to production unreviewed.

# 2. Add only that fix to the current production release

# Create a temporary branch starting at the release you're running
git switch -c hotfix/1.0-fetch-timeout prod/1.0-2026.12.24

# Copy the fix's commits onto it
git cherry-pick -x upstream/1.0..fix/1.0-fetch-timeout

# 3. Test, then tag and deploy

# Tag the tested commit as a new release
git tag -a prod/1.0-2026.12.24.1

# Upload the tag
git push origin prod/1.0-2026.12.24.1

# 4. Remove the temporary branch; the tag keeps its commits

# Move off the hotfix branch, since you can't delete the branch you're on
git switch fix/1.0-fetch-timeout

# Delete the temporary branch
git branch -D hotfix/1.0-fetch-timeout
```

- **Still test before tagging.** There's less to test, but it isn't optional.
- **Add the fix to staging at the next rebuild,** or the next release will lose it.

## 14. Clean up after a merge

```bash
# Download the latest upstream
git fetch upstream

# Move off your PR branch so it can be deleted
git switch --detach upstream/1.0

# Delete the branch on your computer
git branch -D fix/1.0-fetch-timeout

# Delete the branch on your fork
git push origin --delete fix/1.0-fetch-timeout
```

Confirm on GitHub that the PR says **Merged** first, because `-D` deletes without checking.
Then rebuild staging without that branch.

Your fork's copies of the project's branches don't update themselves. Team review uses them
as its base. To bring one up to date:

```bash
# Update your fork's 1.0 to match upstream's (source:destination)
git push origin refs/remotes/upstream/1.0:refs/heads/1.0
```

Or select the branch in your fork on GitHub and use **Sync fork**.

## Checklist

**New project**
- [ ] Contribution rules read, project profile filled in
- [ ] Forked with all branches
- [ ] `upstream` added, pushing to it disabled
- [ ] Name, email and `rerere` set

**Each PR**
- [ ] No existing issue or PR covers it
- [ ] Branch started from a fresh `upstream/<target>` and named correctly
- [ ] Built, tested and self-reviewed; no secrets
- [ ] **Team review approved**, review-only PR closed without merging
- [ ] **Base branch checked**
- [ ] Description complete, related issues and PRs linked

**Each production release**
- [ ] Staging rebuilt, or hotfix made from the current tag
- [ ] Earlier hotfixes included
- [ ] Every included change has team approval of its latest commit
- [ ] Tested
- [ ] New tag, with its contents listed in the message
- [ ] Previous tag noted for rollback

## Project profile

Copy and fill in one per fork.

```markdown
### PROJECT
- Main project:
- My fork:
- Default branch:
- Target branches for my work:
- Fix main branch first, then backport? (yes/no):
- Commit message style:
- Sign-off required? (yes/no):
- CLA required? (yes/no, link):
- PR template? (yes/no):
- Build command:
- Test command:
- Security contact:
- Current production tag:
- Rules checked on (date):
```

## Addendum: process diagram

```
                 SETUP (once per project)
     +------------------------------------------+
     | Check rules -> Fork -> Clone -> Upstream |
     +--------------------+---------------------+
                          |
                          v
     +------------------------------------------+
     | Branch from upstream/1.0                 |
     | Commit -> Test -> Push to your fork      |<----+
     +--------------------+---------------------+     |
                          |                           |
                          v                           |
     +------------------------------------------+     |
     | TEAM REVIEW (PR inside your fork)        |-----+
     +--------------------+---------------------+  changes
                          |                        needed
          approved: close PR, do NOT merge
                          |
           +--------------+--------------+
           |                             |
           v                             v
     MAIN PROJECT                  WHAT YOU RUN
  +------------------+       +------------------------+
  | Open upstream PR |       | Merge into staging/1.0 |
  +--------+---------+       +-----------+------------+
           |                             |
           v                             v
  +------------------+       +------------------------+
  | Maintainer review|       | Test                   |
  +--------+---------+       +-----------+------------+
           |                             |
           v                             v
  +------------------+       +------------------------+
  | Merged upstream  |       | Tag prod/1.0-DATE      |
  +--------+---------+       +-----------+------------+
           |                             |
           v                             v
  +------------------+       +------------------------+
  | Delete branch,   |       | Deploy                 |
  | rebuild staging  |       | (rollback: older tag)  |
  +------------------+       +------------------------+


  URGENT FIX (after team review)

  Current prod tag -> hotfix branch -> cherry-pick fix
                   -> Test -> New tag -> Deploy

  NOTES
  * Maintainer asks for changes: commit, then team review again.
  * site/ changes: team review, then staging. No upstream PR.
  * Urgent fixes must also go into the next staging rebuild.
```