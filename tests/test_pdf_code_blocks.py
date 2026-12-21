"""MinerU's accurate tier already wraps some code blocks in ```lang ... ``` fences while leaving others (e.g.
pseudocode) unfenced. Wrapping every `type: "code"` block unconditionally in ``` ... ``` turned the inner closing
fence into the outer block's close and the outer closing fence into a new opening fence, swallowing subsequent
headings, paragraphs and figures into a single code block until the next fence in the paper.

Run from the repo root:
    python3 -m unittest discover tests
"""
import unittest

from textfold import markdown, pdfdoc


def _doc(*blocks):
    return {"metadata": {"file_suffix": "pdf"}, "pages": [{"page_idx": 0, "blocks": list(blocks)}]}


class PdfCodeBlocks(unittest.TestCase):
    def test_already_fenced_code_does_not_swallow_following_sections(self):
        sc = _doc(
            {"type": "paragraph_title", "content": "4 Design", "level": 1},
            {"type": "text", "content": "Intro paragraph before code."},
            {"type": "code", "content": "```python\nimport Parrot as P\ndef run():\n    return 1\n```"},
            {"type": "text", "content": "Paragraph after code."},
            {"type": "paragraph_title", "content": "5 Optimizations", "level": 1},
            {"type": "text", "content": "Body of section 5."},
        )
        _, _, md = pdfdoc.to_markdown(sc, "paper.pdf")
        html, _ = markdown.to_html(md)

        self.assertIn("```python\nimport Parrot as P\ndef run():\n    return 1\n```", md)
        self.assertNotIn("```\n```python", md)
        self.assertIn('<code class="language-python">', html)
        self.assertIn("<p>Paragraph after code.</p>", html)
        self.assertIn("5 Optimizations</h2>", html)
        self.assertIn("<p>Body of section 5.</p>", html)

    def test_unfenced_code_is_wrapped(self):
        sc = _doc(
            {"type": "code", "content": "Data: Q: the request queue\nQ.sort()"},
            {"type": "text", "content": "Following paragraph."},
        )
        _, _, md = pdfdoc.to_markdown(sc, "paper.pdf")
        html, _ = markdown.to_html(md)

        self.assertIn("```\nData: Q: the request queue\nQ.sort()\n```", md)
        self.assertIn("<pre><code>Data: Q: the request queue\nQ.sort()\n</code></pre>", html)
        self.assertIn("<p>Following paragraph.</p>", html)

    def test_inner_backticks_use_longer_fence(self):
        sc = _doc(
            {"type": "code", "content": "example:\n```\ninner\n```\nend"},
            {"type": "text", "content": "Still normal text."},
        )
        _, _, md = pdfdoc.to_markdown(sc, "paper.pdf")
        html, _ = markdown.to_html(md)

        self.assertIn("````\nexample:\n```\ninner\n```\nend\n````", md)
        self.assertIn("<p>Still normal text.</p>", html)

    def test_tilde_fenced_code_is_unwrapped_cleanly(self):
        sc = _doc(
            {"type": "code", "content": "~~~txt\nhello\n~~~"},
            {"type": "text", "content": "After tilde code."},
        )
        _, _, md = pdfdoc.to_markdown(sc, "paper.pdf")
        html, _ = markdown.to_html(md)

        self.assertIn('<code class="language-txt">', html)
        self.assertIn("<p>After tilde code.</p>", html)


if __name__ == "__main__":
    unittest.main()
