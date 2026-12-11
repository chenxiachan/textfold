"""LaTeXML non-body artifacts (pagination divs, RDFa metadata, hidden nodes, noticebox floats, and author footnotes
outside any section) are skipped, while in-section table footnotes, algorithms, and teaser figures stay intact.

Run from the repo root:
    python3 -m unittest tests.test_parse_front_notes
"""
import unittest

from textfold.parse import parse

HTML = """
<article class="ltx_document">
<h1 class="ltx_title ltx_title_document">A Study</h1>
<div class="ltx_authors">Jane Doe<sup>*</sup>, John Roe<sup>†</sup></div>
<div class="ltx_abstract"><h6>Abstract</h6><p class="ltx_p">Abstract text here.</p></div>
<figure id="tab1" class="ltx_float ltx_float_noticebox">
<img src="conf_badge.png"/>
<p class="ltx_p">10th Conference on Robot Learning (CoRL 2026), Austin TX, USA.</p>
</figure>
<span id="footnotex1" class="ltx_note ltx_role_footnotetext"><sup class="ltx_note_mark">*</sup>
<span class="ltx_note_outer"><span class="ltx_note_content"><sup class="ltx_note_mark">*</sup>
Equal contribution. <sup>†</sup>Equal advising.</span></span></span>
<div id="corr1" class="ltx_note ltx_role_corresponding ltx_note_unmarked">Corresponding: a@example.com</div>
<div class="ltx_pagination ltx_role_newpage"></div>
<figure id="S0.F1" class="ltx_figure"><img src="teaser.png"/>
<figcaption class="ltx_caption"><span class="ltx_tag">Figure 1:</span> Teaser.</figcaption></figure>
<section class="ltx_section" id="S1"><h2 class="ltx_title ltx_title_section">1 Introduction</h2>
<div class="ltx_para"><p class="ltx_p">Body text.<span class="ltx_note ltx_role_footnote"><sup class="ltx_note_mark">1</sup>
<span class="ltx_note_outer"><span class="ltx_note_content">In-body footnote.</span></span></span></p></div>
<div class="ltx_nodisplay"><img src="hidden.png"/>Hidden text</div>
<div class="ltx_pagination ltx_role_newpage"></div>
<figure id="alg1" class="ltx_float ltx_float_algorithm">
<figcaption class="ltx_caption"><span class="ltx_tag">Algorithm 1</span> Training loop.</figcaption>
<p class="ltx_p">Step 1.</p>
</figure>
<span id="footnotex2" class="ltx_note ltx_role_footnotetext"><sup class="ltx_note_mark">2</sup>
<span class="ltx_note_outer"><span class="ltx_note_content"><sup class="ltx_note_mark">2</sup>
Table footnote in section.</span></span></span>
</section>
<div class="ltx_pagination ltx_role_newpage"></div>
<div about="" class="ltx_rdf" property="dcterms:title"></div>
</article>
"""
META = {"id": "2610.00001", "title": "A Study"}


class ParseFrontNotesTest(unittest.TestCase):
    def test_skips_latexml_non_body_artifacts_and_keeps_section_content(self):
        doc = parse(HTML, META)
        figs = [b for b in doc["blocks"] if b["k"] == "fig"]
        self.assertEqual([f["id"] for f in figs], ["S0.F1", "alg1"])
        self.assertEqual(doc["images"], ["teaser.png"])
        raws = [b["html"] for b in doc["blocks"] if b["k"] == "raw"]
        self.assertEqual(len(raws), 1)
        self.assertIn("footnotex2", raws[0])
        self.assertTrue(any(a["kind"] == "note" for a in doc["atoms"].values()))


if __name__ == "__main__":
    unittest.main()
