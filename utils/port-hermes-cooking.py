#!/usr/bin/env python3
"""Generate the Hermes `cooking` profile skills from the meal-planning plugin.

plugins-hermes/cooking is a Hermes Agent profile distribution. Three of its
skills are generated from plugins-claude/meal-planning/skills/ (MANAGED below):
every file under each source skill directory is copied, modes preserved, and
each SKILL.md is rewritten for Hermes. The fourth skill, cart-handoff, is
hand-written, lives in the same skills/ directory, and is never touched,
deleted or flagged by this script.

Transforms on each SKILL.md, in this order:

  1. Named overlays (OVERLAYS). Each replaces one anchored passage of the
     *source* text and fails the run, naming the overlay, when its anchor is not
     found exactly once. A source edit therefore cannot silently break the port.
     Overlays run first because their anchors are written against the source,
     where frontmatter values and prose are still unwrapped and unrewritten.
  2. fold_when_to_use (utils/skill-frontmatter.py): `when_to_use` is merged into
     `description`; a folded description over 1024 characters is a hard error.
  3. Drop the Claude-only frontmatter keys `disable-model-invocation` and
     `user-invocable` (Hermes ignores them).
  4. `${CLAUDE_PLUGIN_ROOT}/skills/<skill>/` -> `${HERMES_SKILL_DIR}/`.
  5. Slash references: `/meal-planning:<skill>` -> `/<skill>`, with
     grocery-cart mapped to cart-handoff; any remaining bare `grocery-cart`
     token becomes `cart-handoff`.
  6. A residual check: a rendered skill that still mentions a browser, a store
     connector, Instacart, grocery-cart, a `meal-planning:` reference or
     CLAUDE_PLUGIN_ROOT is a hard error.

Usage:
  python3 utils/port-hermes-cooking.py           # regenerate
  python3 utils/port-hermes-cooking.py --check   # exit non-zero on drift, no writes
"""

import os
import re
import stat
import sys
from importlib.util import module_from_spec, spec_from_file_location
from pathlib import Path

_here = Path(__file__).parent
_spec = spec_from_file_location("skill_frontmatter", _here / "skill-frontmatter.py")
_fm = module_from_spec(_spec)
_spec.loader.exec_module(_fm)

ROOT = _here.parent
SRC_BASE = ROOT / "plugins-claude" / "meal-planning" / "skills"
DST_BASE = ROOT / "plugins-hermes" / "cooking" / "skills"
# The generated skills. Anything else under DST_BASE (cart-handoff) is
# hand-written and invisible to this script.
MANAGED = ["add-recipe", "meal-plan", "whats-for-dinner"]
MAX_DESCRIPTION = 1024
DROPPED_KEYS = ("disable-model-invocation", "user-invocable")
SLASH_MAP = {
    "add-recipe": "/add-recipe",
    "meal-plan": "/meal-plan",
    "whats-for-dinner": "/whats-for-dinner",
    "grocery-cart": "/cart-handoff",
}
# Case-insensitive; a hit in a rendered SKILL.md is a hard error.
FORBIDDEN = [
    r"instacart",
    r"browser",
    r"store connector",
    r"grocery-cart",
    r"meal-planning:",
    r"CLAUDE_PLUGIN_ROOT",
]

# (name, skill, anchor, replacement). The anchor is exact source text, line
# breaks included, and must occur exactly once in that skill's SKILL.md.
OVERLAYS = [
    (
        "add-recipe-intro-handoff",
        "add-recipe",
        "`grocery-cart` can source them.",
        "`cart-handoff` can build its shopping handoff from them.",
    ),
    (
        "add-recipe-step5-no-store-access",
        "add-recipe",
        "For any that doesn't:\n"
        "\n"
        "1. Check the store for the product to confirm it exists and capture its exact\n"
        "   product string. Use the browser or whatever store connector is available.\n"
        "2. If it genuinely isn't carried, classify it as home-sourced with a note. That's\n"
        "   a real finding worth surfacing, not a gap to paper over — it tells the user a\n"
        "   planned meal has an unsourceable ingredient before they plan around it.\n"
        "3. Collect every new canonical and report it at the end so the mapping document\n"
        "   can be updated. The mapping is the join key for the whole system; letting it\n"
        "   drift silently breaks cart building later.\n",
        "This profile has no store access: do not verify products against any\n"
        "store. For a canonical that is missing from the mapping, keep the line and\n"
        "classify it by the contracts' rules from what the recipe says. Collect every\n"
        'such canonical and list it in the closing report as "new canonical — store\n'
        'availability unverified", so the mapping document can be updated. It is\n'
        "resolved later, at cart-building time, outside this profile. The mapping is\n"
        "the join key for the whole system; letting it drift silently breaks cart\n"
        "building later.\n",
    ),
    (
        "add-recipe-report-unverified-canonicals",
        "add-recipe",
        "- Ingredients the store doesn't carry, and which meals they block\n",
        "- New canonicals whose store availability is unverified, and which meals depend on them\n",
    ),
    (
        "meal-plan-description-handoff",
        "meal-plan",
        "Hands off to grocery-cart for sourcing.",
        "Hands off to cart-handoff to build the shopping handoff.",
    ),
    (
        "meal-plan-intro-handoff",
        "meal-plan",
        "`/meal-planning:grocery-cart` sources from",
        "`/cart-handoff` builds its handoff from",
    ),
    (
        "whats-for-dinner-no-order",
        "whats-for-dinner",
        "session that ends in a grocery order.",
        "session that ends in a saved plan and a shopping handoff.",
    ),
]


def source_files(src: Path):
    """Relative paths of every file under src."""
    out = []
    for dirpath, _dirs, files in os.walk(src):
        for f in files:
            out.append(Path(dirpath, f).relative_to(src))
    return sorted(out)


def fail(msg: str):
    print(f"ERROR: {msg}", file=sys.stderr)
    sys.exit(1)


def apply_overlays(skill: str, text: str, label: str) -> str:
    for name, o_skill, anchor, repl in OVERLAYS:
        if o_skill != skill:
            continue
        n = text.count(anchor)
        if n != 1:
            fail(
                f"overlay '{name}': anchor found {n} times in {label} "
                "(expected exactly 1); the source changed, update OVERLAYS in "
                "utils/port-hermes-cooking.py"
            )
        text = text.replace(anchor, repl)
    return text


def drop_keys(text: str) -> str:
    m = re.match(r"^(---\n)(.*?\n)(---\n)", text, re.S)
    if not m:
        return text
    keep = [
        l
        for l in m.group(2).splitlines()
        if not any(l.startswith(f"{k}:") for k in DROPPED_KEYS)
    ]
    return m.group(1) + "\n".join(keep) + "\n" + m.group(3) + text[m.end() :]


def rewrite_slashes(text: str) -> str:
    def repl(m):
        return SLASH_MAP[m.group(1)]

    text = re.sub(
        r"/meal-planning:(" + "|".join(map(re.escape, SLASH_MAP)) + r")\b", repl, text
    )
    return re.sub(r"\bgrocery-cart\b", "cart-handoff", text)


def render_skill_md(skill: str, src_file: Path) -> bytes:
    label = str(src_file.relative_to(ROOT))
    text = apply_overlays(skill, src_file.read_text(), label)
    try:
        text = _fm.fold_when_to_use(text)
        desc = _fm.frontmatter_value(text, "description") or ""
    except ValueError as e:
        fail(f"{label}: {e}")
    if len(desc) > MAX_DESCRIPTION:
        fail(
            f"{label}: folded description is {len(desc)} chars "
            f"(limit {MAX_DESCRIPTION}); shorten description/when_to_use"
        )
    text = drop_keys(text)
    text = re.sub(
        r"\$\{CLAUDE_PLUGIN_ROOT\}/skills/[A-Za-z0-9_.-]+/",
        "${HERMES_SKILL_DIR}/",
        text,
    )
    text = rewrite_slashes(text)
    for pat in FORBIDDEN:
        hit = re.search(pat, text, re.I)
        if hit:
            fail(
                f"{label}: rendered skill still contains '{hit.group(0)}' "
                "(no overlay neutralises it); add one to OVERLAYS in "
                "utils/port-hermes-cooking.py"
            )
    # A comment right after the frontmatter is plain body text to Hermes
    # (parse_frontmatter in agent/skill_utils.py splits on the closing fence).
    m = re.match(r"^---\n.*?\n---\n", text, re.S)
    notice = (
        "<!-- Generated by utils/port-hermes-cooking.py from "
        f"plugins-claude/meal-planning/skills/{skill}/SKILL.md. Do not edit. -->\n"
    )
    text = text[: m.end()] + "\n" + notice + text[m.end() :]
    return text.encode()


def dest_files(dst: Path):
    out = []
    for dirpath, _dirs, files in os.walk(dst):
        for f in files:
            out.append(Path(dirpath, f).relative_to(dst))
    return out


def main(check: bool) -> int:
    drift = []

    def note(msg):
        drift.append(msg)
        print(f"DRIFT: {msg}", file=sys.stderr)

    # Render everything and look for symlinks first, so any failure leaves the
    # tree untouched.
    wants = {}
    for s in MANAGED:
        src = SRC_BASE / s
        if not src.is_dir():
            fail(f"source skill missing: {src.relative_to(ROOT)}")
        wants[s] = {}
        for rel in source_files(src):
            if rel.name == "SKILL.md" and rel.parent == Path("."):
                wants[s][rel] = render_skill_md(s, src / rel)
            else:
                wants[s][rel] = (src / rel).read_bytes()
    for s in MANAGED:
        dst = DST_BASE / s
        if not dst.is_dir():
            continue
        for dirpath, dirs, files in os.walk(dst):
            for n in dirs + files:
                if os.path.islink(os.path.join(dirpath, n)):
                    fail(
                        f"{Path(dirpath, n).relative_to(ROOT)} is a symlink; Hermes "
                        "rejects symlinks in a distribution; remove it and re-run"
                    )

    for s in MANAGED:
        src = SRC_BASE / s
        dst = DST_BASE / s
        label = dst.relative_to(ROOT)
        want = wants[s]
        have = set(dest_files(dst)) if dst.is_dir() else set()

        for rel in sorted(have - set(want)):
            note(f"{label}/{rel} has no source (run utils/port-hermes-cooking.py)")
            if not check:
                (dst / rel).unlink()
        for rel, data in sorted(want.items()):
            out = dst / rel
            mode = stat.S_IMODE((src / rel).stat().st_mode)
            if not out.exists() or out.read_bytes() != data:
                note(f"{label}/{rel} differs from its generated form")
            elif stat.S_IMODE(out.stat().st_mode) != mode:
                note(f"{label}/{rel} mode differs from its source")
            else:
                continue
            if not check:
                out.parent.mkdir(parents=True, exist_ok=True)
                out.write_bytes(data)
                out.chmod(mode)
        if not check and dst.is_dir():
            # Prune directories left empty by deleted files.
            for dirpath, _d, _f in sorted(os.walk(dst, topdown=False)):
                if not os.listdir(dirpath) and Path(dirpath) != dst:
                    os.rmdir(dirpath)
            print(f"ported: {label}")

    if check:
        if not drift:
            print("no drift — plugins-hermes/cooking generated skills are current")
        return 1 if drift else 0
    return 0


if __name__ == "__main__":
    if any(a != "--check" for a in sys.argv[1:]):
        sys.exit(f"usage: {sys.argv[0]} [--check]")
    sys.exit(main(bool(sys.argv[1:])))
