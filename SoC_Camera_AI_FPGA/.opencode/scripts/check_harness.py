#!/usr/bin/env python3
"""Verify that skill, agent, and command references in the harness resolve.

Checks:
  - routing-table skill references in chip-design.md
  - required-skill bullets in subagent files
  - `load <skill>` references in command files
  - command `agent:` targets and the configured default_agent
  - deprecated V1 `permission:` frontmatter

Exit status is 1 when an error is found, 0 otherwise. Optional-pack skills
that are installed but not enabled produce warnings, not errors.
"""

import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
OPENCODE = ROOT / ".opencode"
CONFIG = OPENCODE / "opencode.json"
DEFAULT_LOADED = OPENCODE / "skills"
DEFAULT_OPTIONAL = OPENCODE / "skills-optional"
BACKTICK_RE = re.compile(r"`([^`]+)`")
LOAD_RE = re.compile(r"load\s+`([^`]+)`")
BULLET_RE = re.compile(r"^-\s+`([^`]+)`\s*$")
MODES = {"primary", "subagent", "all"}


def parse_frontmatter(path):
    text = path.read_text(encoding="utf-8")
    if not text.startswith("---"):
        return {}, text, 0
    end = text.find("\n---", 3)
    if end < 0:
        return {}, text, 0
    data = {}
    for line in text[3:end].splitlines():
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        if line.startswith((" ", "\t")):
            continue
        key, sep, value = line.partition(":")
        if sep:
            data[key.strip()] = value.strip()
        else:
            data[line.strip()] = True
    body = text[end + 4 :]
    first_body_line = text[: end + 4].count("\n") + 1
    return data, body, first_body_line


def configured_skill_roots():
    """Return (loaded_roots, optional_roots) from config plus defaults."""
    loaded, optional = [], []
    if CONFIG.is_file():
        try:
            config = json.loads(CONFIG.read_text(encoding="utf-8"))
        except json.JSONDecodeError:
            config = {}
        for raw in (config.get("skills") or {}).get("paths", []) or []:
            path = Path(raw).expanduser()
            if not path.is_absolute():
                path = (ROOT / path).resolve()
            if path.is_dir() and path not in loaded:
                loaded.append(path)
    if DEFAULT_LOADED.is_dir() and DEFAULT_LOADED not in loaded:
        loaded.append(DEFAULT_LOADED)
    if DEFAULT_OPTIONAL.is_dir() and DEFAULT_OPTIONAL not in optional:
        optional.append(DEFAULT_OPTIONAL)
    for root in list(loaded):
        candidate = root.parent / "skills-optional"
        if candidate.is_dir() and candidate not in optional:
            optional.append(candidate)
    return tuple(loaded), tuple(optional)


def discover_skills():
    loaded, optional = {}, {}
    loaded_roots, optional_roots = configured_skill_roots()
    for roots, target in ((loaded_roots, loaded), (optional_roots, optional)):
        for root in roots:
            for skill_file in root.rglob("SKILL.md"):
                target.setdefault(skill_file.parent.name, []).append(
                    skill_file.parent
                )
    return loaded, optional


def discover_definitions(directory):
    result = {}
    if not directory.is_dir():
        return result
    for path in sorted(directory.glob("*.md")):
        frontmatter, body, body_line = parse_frontmatter(path)
        result[path.stem] = {
            "path": path,
            "frontmatter": frontmatter,
            "body": body,
            "body_line": body_line,
        }
    return result


def main():
    errors, warnings = [], []
    loaded_skills, optional_skills = discover_skills()
    agents = discover_definitions(OPENCODE / "agent")
    commands = discover_definitions(OPENCODE / "command")
    agent_ids = set(agents)
    optional_ids = set(optional_skills)

    def check_skill(token, location):
        if token in loaded_skills:
            return
        if token in optional_ids:
            warnings.append(
                "%s references optional skill '%s' (pack not enabled)"
                % (location, token)
            )
            return
        errors.append(
            "%s references unknown skill '%s'" % (location, token)
        )

    for agent_id, agent in agents.items():
        frontmatter = agent["frontmatter"]
        location = agent["path"].relative_to(ROOT)
        if "mode" in frontmatter and frontmatter["mode"] not in MODES:
            errors.append(
                "%s has invalid mode '%s'" % (location, frontmatter["mode"])
            )
        if "mode" not in frontmatter:
            warnings.append("%s has no mode (defaults to primary)" % location)
        if "permission" in frontmatter:
            if "permissions" in frontmatter:
                errors.append(
                    "%s mixes V1 `permission` and V2 `permissions`"
                    % location
                )
            else:
                warnings.append(
                    "%s uses deprecated V1 `permission` frontmatter"
                    % location
                )

        for offset, line in enumerate(agent["body"].splitlines()):
            line_number = agent["body_line"] + offset
            bullet = BULLET_RE.match(line)
            if bullet:
                check_skill(
                    bullet.group(1).strip(),
                    "%s:%d" % (location, line_number),
                )
            if agent_id == "chip-design" and line.startswith("|"):
                cells = [cell.strip() for cell in line.strip().strip("|").split("|")]
                if len(cells) < 2 or set(cells[0]) <= set("-: "):
                    continue
                for token in BACKTICK_RE.findall(cells[1]):
                    token = token.strip()
                    if token in loaded_skills or token in agent_ids:
                        continue
                    if token in optional_ids:
                        warnings.append(
                            "%s:%d routing reference '%s' is in the "
                            "optional pack, which is not enabled"
                            % (location, line_number, token)
                        )
                        continue
                    errors.append(
                        "%s:%d routing reference '%s' is not an installed "
                        "skill or agent" % (location, line_number, token)
                    )

    for command_id, command in commands.items():
        location = command["path"].relative_to(ROOT)
        target = command["frontmatter"].get("agent")
        if target and target not in agent_ids:
            errors.append(
                "%s targets unknown agent '%s'" % (location, target)
            )
        if "description" not in command["frontmatter"]:
            warnings.append("%s has no description" % location)
        for offset, line in enumerate(command["body"].splitlines()):
            line_number = command["body_line"] + offset
            for token in LOAD_RE.findall(line):
                check_skill(
                    token.strip(), "%s:%d" % (location, line_number)
                )

    config_path = OPENCODE / "opencode.json"
    if config_path.is_file():
        config = json.loads(config_path.read_text(encoding="utf-8"))
        default_agent = config.get("default_agent")
        if default_agent:
            if default_agent not in agent_ids:
                errors.append(
                    "%s default_agent '%s' is not a defined agent"
                    % (config_path.relative_to(ROOT), default_agent)
                )
            else:
                mode = agents[default_agent]["frontmatter"].get(
                    "mode", "primary"
                )
                if mode not in ("primary", "all"):
                    errors.append(
                        "%s default_agent '%s' has mode '%s'"
                        % (
                            config_path.relative_to(ROOT),
                            default_agent,
                            mode,
                        )
                    )

    print(
        "Harness: %d agents, %d commands, %d loaded skills, "
        "%d optional skills"
        % (
            len(agents),
            len(commands),
            len(loaded_skills),
            len(optional_skills),
        )
    )
    for warning in warnings:
        print("WARN  " + warning)
    for error in errors:
        print("ERROR " + error)
    if errors:
        print("FAIL: %d error(s), %d warning(s)" % (len(errors), len(warnings)))
        return 1
    print("PASS: %d warning(s)" % len(warnings))
    return 0


if __name__ == "__main__":
    sys.exit(main())
