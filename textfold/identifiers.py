"""Identifiers pasted from citations, publisher links or a reference manager."""
import re
from urllib.parse import unquote

MODERN = r"\d{2}(?:0[1-9]|1[0-2])\.\d{4,5}"
ARCHIVE = r"(?:astro-ph|cond-mat|gr-qc|hep-(?:ex|lat|ph|th)|math-ph|nucl-(?:ex|th)|physics|quant-ph|nlin|cs|math|q-bio|stat|econ|adap-org|alg-geom|ao-sci|atom-ph|bayes-an|chao-dyn|chem-ph|cmp-lg|comp-gas|dg-ga|funct-an|mtrl-th|patt-sol|plasm-ph|q-alg|solv-int|supr-con)(?:\.[a-z]{2})?"
LEGACY = rf"{ARCHIVE}/\d{{7}}"
ARXIV = rf"(?:{MODERN}|{LEGACY})"
PREFIX = r"(?:arxiv\s*[:：]\s*|(?:export\.)?arxiv\.org/(?:abs|pdf|html)/|10\.48550/arxiv\.)"
PMID_PREFIX = r"(?:PMID\s*[:：]?\s*|pubmed\.ncbi\.nlm\.nih\.gov/|europepmc\.org/article/MED/)"
REF = re.compile(rf"(?<![\w.])(?:{PREFIX}?(?P<arxiv>{ARXIV})(?:v\d+)?(?:\.pdf)?(?![\w])"
                 r"|(?P<pmc>(?:PMC|PPR)\d{4,9})\b"
                 rf"|{PMID_PREFIX}(?P<pmid>\d{{1,9}})\b"
                 r"|(?P<doi>10\.\d{4,9}/[^\s\"<>?#，；。【】]+))", re.I)
SEPARATOR = re.compile(r"[,;](?=(?:https?://|doi:|arxiv:|10\.\d{4,9}/|\d{4}\.\d{4,5}\b|PMC\d|PPR\d))", re.I)


def extract(text):
    refs, seen, unmatched, duplicates = [], set(), [], 0
    for line in unquote(text).splitlines():
        line = line.strip()
        if not line:
            continue
        matches = list(REF.finditer(SEPARATOR.sub(" ", line)))
        if not matches:
            unmatched.append(line)
        for m in matches:
            ref = m.group(m.lastgroup).rstrip(".,;:!』」）")
            while ref.endswith((")", "]", "}")):
                close = ref[-1]
                if ref.count(close) <= ref.count({")": "(", "]": "[", "}": "{"}[close]):
                    break
                ref = ref[:-1]
            if m.lastgroup == "pmid":
                ref = "PMID:" + ref
            key = ref.lower()
            if key in seen:
                duplicates += 1
            else:
                seen.add(key)
                refs.append(ref)
    return refs, duplicates, unmatched
