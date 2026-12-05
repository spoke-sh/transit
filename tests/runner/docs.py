"""Check repository Markdown links and fences without external dependencies."""
from pathlib import Path
import os
import re

from paths import ROOT as root


def roadmap_errors(directory):
    """Keep delivery ownership in the numbered files and the two index tables."""
    failures = []
    milestones = {}
    pattern = re.compile(r"([0-9]{2})-[a-z0-9]+(?:-[a-z0-9]+)*\.md")
    for path in sorted(directory.iterdir()):
        match = pattern.fullmatch(path.name)
        if path.is_file() and match:
            number = int(match[1])
            if number in milestones:
                failures.append(f"duplicate milestone number {number}")
            milestones[number] = path
        elif not path.is_file() or path.name not in {"README.md", "AGENTS.md"}:
            failures.append(f"unexpected roadmap entry {path.name}")
    for name in ("README.md", "AGENTS.md"):
        if not (directory / name).is_file():
            failures.append(f"missing {name}")
    if sorted(milestones) != list(range(1, len(milestones) + 1)) or not milestones:
        failures.append("milestones must be numbered contiguously from 01")
    if not (directory / "README.md").is_file():
        return failures

    index = (directory / "README.md").read_text()
    if re.findall(r"^## (.+)$", index, re.M) != ["Delivery phases", "Milestone sequence"]:
        failures.append("README must contain only Delivery phases and Milestone sequence sections")
    rows = re.findall(
        r"^\| (\d+) \| \[([^\n]+?)\]\(([^)#]+\.md)\) \| "
        r"(Planned|In Progress|Completed) \| ([^\n]+) \|$", index, re.M,
    )
    if [int(row[0]) for row in rows] != sorted(milestones):
        failures.append("index must list every milestone exactly once in number order")
    indexed = {int(row[0]): row for row in rows}
    phases = re.findall(r"^\| \[([^\n]+?)\]\(#([^\n]+?)\) \| (\d+)–(\d+) \|", index, re.M)
    covered = []
    for label, anchor, first, last in phases:
        start, end = int(first), int(last)
        if start > end:
            failures.append(f"empty phase range {label}")
        covered.extend(range(start, end + 1))
        heading = "### Phase " + label
        if heading not in index:
            failures.append(f"missing phase group {label}")
            continue
        expected_anchor = re.sub(r"[^\w\- ]", "", heading[4:].lower()).replace(" ", "-")
        if anchor != expected_anchor:
            failures.append(f"incorrect phase link {label}")
        group = index.split(heading + "\n", 1)[1].split("\n### ", 1)[0]
        if [int(n) for n in re.findall(r"^\| (\d+) \|", group, re.M)] != list(range(start, end + 1)):
            failures.append(f"phase group does not match range {label}")
    if covered != sorted(milestones):
        failures.append("phase ranges must cover the sequence exactly once in order")

    headings = ["Outcome and scope", "Design", "Delivery checklist", "Acceptance checklist", "Delivered scope and evidence"]
    for number, path in milestones.items():
        content = path.read_text()
        prose = re.sub(r"^```[^\n]*\n.*?^```[ \t]*$", "", content, flags=re.M | re.S)
        anchors = [re.sub(r"[^\w\- ]", "", heading.lower()).replace(" ", "-")
                   for heading in re.findall(r"^#{1,6} (.+)$", prose, re.M)]
        if len(anchors) != len(set(anchors)):
            failures.append(f"{path.name}: headings must have unique anchors")
        title = re.match(r"# (\d+)\. (.+)\n", content)
        status = re.search(r"^\[Roadmap\]\(README\.md\).*?\*\*Status:\*\* (Planned|In Progress|Completed)\s*$", content, re.M)
        row = indexed.get(number)
        if not title or int(title[1]) != number:
            failures.append(f"{path.name}: title must match file number")
        if not status or not row or row[2] != path.name or row[3] != status[1] or not title or row[1] != title[2]:
            failures.append(f"{path.name}: index title, file and status must match header")
        if re.findall(r"^## (.+)$", prose, re.M) != headings:
            failures.append(f"{path.name}: missing or reordered milestone sections")
            continue
        for heading in ("Delivery checklist", "Acceptance checklist"):
            body = prose.split("## " + heading + "\n", 1)[1].split("\n## ", 1)[0]
            if not re.search(r"^- \[[ xX]\] \S", body, re.M):
                failures.append(f"{path.name}: {heading} needs executable checklist items")
            if status and status[1] == "Completed" and re.search(r"^- \[ \]", body, re.M):
                failures.append(f"{path.name}: Completed milestone has open {heading.lower()} items")
        if status and status[1] == "In Progress":
            outcome = prose.split("## Outcome and scope\n", 1)[1].split("\n## ", 1)[0]
            if "**Next delivery:**" not in outcome or not re.search(r"\*\*Planning review target:\*\* \d{4}-\d{2}-\d{2}", outcome):
                failures.append(f"{path.name}: In Progress needs a next delivery and dated forecast review")
    return failures


files = [root / "README.md", root / "AGENTS.md"]
for source in ("docs", "contracts", "examples", "packages", "sdks", "apps", "deploy", "charts", "launchers", "nix", "tasks", "tests", "bindings", "build"):
    for directory, children, names in os.walk(root / source):
        # Check source documentation, not downloaded tools or generated output.
        children[:] = sorted(name for name in children if not name.startswith(".") and name not in {"node_modules", "zig-out", "zig-pkg", "dist", "coverage"})
        files.extend(Path(directory) / name for name in sorted(names) if name.endswith(".md"))
errors = [f"docs/roadmap: {failure}" for failure in roadmap_errors(root / "docs/roadmap")]
links = 0
for file in files:
    content = file.read_text()
    if not content.endswith("\n") or len(re.findall(r"^```", content, re.M)) % 2:
        errors.append(f"{file.relative_to(root)}: missing newline or unbalanced code fence")
    # Fenced examples can contain syntax such as Python's Codec[T](Protocol),
    # which resembles a Markdown link but is literal code.
    prose = re.sub(r"^```[^\n]*\n.*?^```[ \t]*$", "", content, flags=re.M | re.S)
    for target in re.findall(r"(?<!!)\[[^\]]*\]\(([^)]+)\)", prose):
        if re.match(r"^[a-z][a-z0-9+.-]*:", target):
            continue
        path, _, anchor = target.partition("#")
        destination = file.parent / path if path else file
        links += 1
        if not destination.exists():
            errors.append(f"{file.relative_to(root)}: missing {target}")
        elif anchor and destination.suffix == ".md":
            headings = re.findall(r"^#{1,6}\s+(.+)$", destination.read_text(), re.M)
            slugs = [re.sub(r"[^\w\- ]", "", h.lower()).replace(" ", "-") for h in headings]
            if anchor not in slugs:
                errors.append(f"{file.relative_to(root)}: missing heading {target}")
if errors:
    raise SystemExit("\n".join(errors))
print(f"Documentation: {links} local links across {len(files)} files passed")
