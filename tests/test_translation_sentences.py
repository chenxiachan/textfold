"""A reply's sentences as assemble() reads them: as a list also when a JSON-mode model gave a plain string, a
JSON-encoded array, or null/object entries; surplus sentences joined onto the last without a stray space in Chinese,
Japanese and Korean; and a paragraph's Key on a sentence that has words when the model merged two.

Run from the repo root:
    python3 -m unittest tests.test_translation_sentences
"""
import json
import unittest

from textfold import translate
from textfold.tokens import plain, split_sentences, tokenize_text


def _unit(text, *, ev=(0,), take="Core result", reason="Because it scales", topic="Core result", atoms=None):
    toks = []
    atoms = dict(atoms or {})
    # Split on ⟦aN⟧ placeholders so tests can attach real atoms
    pos = 0
    for part in text.split("⟦"):
        if pos == 0:
            tokenize_text(part, None, toks)
            pos = 1
            continue
        aid, rest = part.split("⟧", 1)
        toks.append({"a": aid})
        tokenize_text(rest, None, toks)
    sents = split_sentences(toks)
    brief = []
    tokenize_text(take, None, brief)
    tn = len(brief)
    if reason:
        brief.append({"t": ".", "s": 1})
        tokenize_text(reason, None, brief)
    brief.append({"t": "."})
    top = []
    tokenize_text(topic, None, top)
    return {
        "id": "abstract1.1",
        "role": "abstract",
        "toks": toks,
        "sents": sents,
        "lad": {"role": "result", "ev": list(ev), "brief": brief, "tn": tn, "topic": top},
    }, atoms


def _sent_texts(z, atoms):
    return [plain(z["toks"][a:b], atoms) for a, b in z["sents"]]


class TranslateSentencesTest(unittest.TestCase):
    def test_a_surplus_cjk_sentence_joins_the_last_without_a_space(self):
        u, atoms = _unit(
            "Intro. Value is ⟦a0⟧.",
            atoms={"a0": {"kind": "math", "alt": "x=1", "html": "<math/>", "text": ""}},
        )
        reply = {
            "sentences": ["引言。", "结果如下。", "取值为 ⟦a0 $x=1$⟧。"],
            "takeaway": "取值为 ⟦a0⟧",
            "reason": "",
            "topic": "取值",
        }
        z = translate.assemble(u, reply, atoms, "zh", lambda w: None)
        self.assertIn("a0", {tk["a"] for tk in z["toks"] if "a" in tk})
        self.assertEqual(_sent_texts(z, atoms)[1], "结果如下。取值为 $x=1$。")

    def test_handles_non_list_or_null_sentence_shapes(self):
        u1, atoms1 = _unit("Single sentence.")
        z_str = translate.assemble(
            u1, {"sentences": "单一句子。", "takeaway": "单句", "reason": "", "topic": "单句"}, atoms1, "zh", lambda w: None
        )
        self.assertEqual(_sent_texts(z_str, atoms1), ["单一句子。"])

        u2, atoms2 = _unit("First sentence. Second sentence.")
        z_json = translate.assemble(
            u2,
            {"sentences": json.dumps(["第一句。", "第二句。"]), "takeaway": "两句", "reason": "", "topic": "两句"},
            atoms2, "zh", lambda w: None,
        )
        self.assertEqual(_sent_texts(z_json, atoms2), ["第一句。", "第二句。"])

        z_null = translate.assemble(
            u2,
            {"sentences": ["第一句。", None, "第二句。"], "takeaway": "两句", "reason": "", "topic": "两句"},
            atoms2, "zh", lambda w: None,
        )
        self.assertEqual(_sent_texts(z_null, atoms2), ["第一句。", "第二句。"])

    def test_merged_sentences_fall_back_to_non_empty_evidence(self):
        u, atoms = _unit("First fact. Key finding here.", ev=(1,))
        reply = {
            "sentences": ["第一事实与关键发现。"],
            "takeaway": "关键发现",
            "reason": "",
            "topic": "关键发现",
        }
        z = translate.assemble(u, reply, atoms, "zh", lambda w: None)
        self.assertIsNotNone(z)
        # Brief alignment should still align against sentence 0 (not empty sentence 1)
        aligned = [tk["m"] for tk in z["lad"]["brief"] if "m" in tk]
        self.assertTrue(aligned)


if __name__ == "__main__":
    unittest.main()
