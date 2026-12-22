"""Check repository Markdown against a Git baseline, including incoming links."""
import collections
import posixpath
import re
import subprocess
import sys
from pathlib import Path
from urllib.parse import unquote

REGISTRY = "scripts/boundaries/modules.txt"


def git(*args):
    return subprocess.check_output(["git", *args])


def snapshot(ref):
    names = (git("ls-tree", "-rz", "--name-only", ref) if ref else
             git("ls-files", "-z", "--cached", "--others", "--exclude-standard"))
    files = {p for p in names.decode().split("\0") if p and (ref or Path(p).is_file())}
    docs = sorted(p for p in files if p.endswith(".md") or p == REGISTRY)
    if not ref:
        return files, {p: Path(p).read_text() for p in docs}
    # One Git process for the whole baseline.
    data = subprocess.run(["git", "cat-file", "--batch"], check=True,
                          input="".join(f"{ref}:{p}\n" for p in docs).encode(),
                          stdout=subprocess.PIPE).stdout
    texts = {}
    offset = 0
    for p in docs:
        end = data.index(b"\n", offset)
        size = int(data[offset:end].split()[-1])
        texts[p] = data[end + 1:end + 1 + size].decode()
        offset = end + size + 2
    return files, texts


def markdown(text):
    fence = None
    for n, line in enumerate(text.splitlines(), 1):
        if fence:
            if re.fullmatch(fence[0] + "{%d,}" % len(fence), line.strip()):
                fence = None
        elif match := re.match(r"^\s*(`{3,}|~{3,})", line):
            fence = match[1]
        else:
            yield n, re.sub(r"(`+)(.*?)\1", lambda m: m[2] if line.startswith("#") else "", line)


def issues(files, texts):
    exports = set()
    for row in texts.get(REGISTRY, "").splitlines():
        if row.strip() and not row.startswith("#"):
            _, module, _, ops = row.split()
            exports.update(module + "." + op for op in ops.split(",") if op != "-")
    anchors = collections.defaultdict(set)
    links = []
    for path, text in texts.items():
        for n, line in markdown(text):
            anchors[path].update(re.findall(r'<a\s+(?:id|name)=["\']([^"\']+)', line))
            if heading := re.match(r"^ {0,3}#{1,6}\s+(.+)", line):
                title = re.sub(r"\[([^]]+)\]\([^)]*\)", r"\1", heading[1])
                slug = re.sub(r"[^\w -]", "", title.lower().strip()).replace(" ", "-")
                key, i = slug, 0
                while key in anchors[path]:
                    i += 1
                    key = f"{slug}-{i}"
                anchors[path].add(key)
            for label, url in re.findall(r"\[([^]]*)\]\((<[^>]*>|(?:[^()\s]|\([^()]*\))+)(?:\s+\"[^\"]*\")?\)", line):
                links.append((path, n, label, url.strip("<>")))
    dirs = {str(d) for f in files for d in Path(f).parents}
    for path, n, label, url in links:
        if label.startswith("api:") and label[4:] not in exports:
            yield path, n, "unknown export " + label
        if re.match(r"^(?:[a-zA-Z][\w+.-]*:|//)", url):
            continue
        name, _, fragment = url.partition("#")
        name = unquote(name.split("?")[0])
        target = posixpath.normpath(posixpath.join(posixpath.dirname(path), name)) if name else path
        if target not in files and target not in dirs:
            yield path, n, "missing " + url
        elif fragment and target.endswith(".md") and unquote(fragment) not in anchors[target]:
            line = re.fullmatch(r"L(\d+)(?:-L(\d+))?", fragment)
            if not line or not 1 <= int(line[1]) <= int(line[2] or line[1]) <= len(texts[target].splitlines()):
                yield path, n, "anchor " + url


def compare(before, after):
    known = collections.Counter((p, msg) for p, _, msg in issues(*before))
    for p, n, msg in issues(*after):
        old = known[p, msg] > 0
        known[p, msg] -= 1
        yield old, f"{p}:{n}: {msg}"


if __name__ == "__main__":
    base = sys.argv[1] if len(sys.argv) > 1 else "HEAD"
    before = (set(), {}) if base == "-" else snapshot(base)
    results = list(compare(before, snapshot(None)))
    for old, message in results:
        if not old or "--known" in sys.argv:
            print("known" if old else "NEW", message)
    count = sum(not old for old, _ in results)
    print(f"Documentation: {count} new, {len(results)-count} known")
    sys.exit(bool(count))
