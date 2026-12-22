import unittest
from check_docs import compare, REGISTRY


class DocumentationTest(unittest.TestCase):
    def test_incoming_links_and_exports(self):
        page = "docs/День.md"
        text = """[old](absent)
[day](../docs/День.md#мой-день)
[api:R.f/2](#проверка)
# Проверка
[external](https://example.test)
~~~md
[example](missing)
~~~
"""
        docs = {"a/index.md": text, page: "# Мой день", REGISTRY: "Visits R - f/2"}
        base = set(docs), docs
        self.assertEqual(list(compare(base, base)), [(True, "a/index.md:1: missing absent")])
        changed = dict(docs, **{page: "# Ночь", REGISTRY: "Visits R - f/3"})
        errors = [msg for old, msg in compare(base, (set(changed), changed)) if not old]
        self.assertEqual(errors, ["a/index.md:2: anchor ../docs/День.md#мой-день",
                                  "a/index.md:3: unknown export api:R.f/2"])
        changed["new.md"] = changed.pop(page)
        self.assertIn((False, "a/index.md:2: missing ../docs/День.md#мой-день"),
                      list(compare(base, (set(changed), changed))))


if __name__ == "__main__":
    unittest.main()
