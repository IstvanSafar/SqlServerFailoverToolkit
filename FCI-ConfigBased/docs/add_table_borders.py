"""
Table borders DOCX fájlokhoz
+ Table fixes
"""

from docx import Document
from docx.oxml import OxmlElement
from docx.oxml.ns import qn
from docx.shared import Twips, Inches
import sys
import os

def set_table_border_and_width(table):
    """
   Border (black, single line, 4pt)
    + Table fix
    """
    tbl = table._element
    tblPr = tbl.tblPr
    if tblPr is None:
        tblPr = OxmlElement('w:tblPr')
        tbl.insert(0, tblPr)

    # Remove existing width settings
    for child in list(tblPr):
        if child.tag == qn('w:tblW'):
            tblPr.remove(child)

    # Set table width to 100% (5000 = 100% in fifths of a percent)
    tblW = OxmlElement('w:tblW')
    tblW.set(qn('w:w'), '5000')
    tblW.set(qn('w:type'), 'pct')  # percentage
    tblPr.insert(0, tblW)

    # Auto-fit table to window
    tblLayout = OxmlElement('w:tblLayout')
    tblLayout.set(qn('w:type'), 'autofit')
    tblPr.append(tblLayout)

    # Create borders element
    tblBorders = OxmlElement('w:tblBorders')
    for border_name in ['top', 'left', 'bottom', 'right', 'insideH', 'insideV']:
        border = OxmlElement(f'w:{border_name}')
        border.set(qn('w:val'), 'single')
        border.set(qn('w:sz'), '4')  # Border width (4 = 0.5pt)
        border.set(qn('w:space'), '0')
        border.set(qn('w:color'), '000000')  # Black
        tblBorders.append(border)

    tblPr.append(tblBorders)

def process_docx(docx_path):
    """
    DOCX process
    """
    if not os.path.exists(docx_path):
        print(f"  [SKIP] Nem talalhato: {docx_path}")
        return False

    doc = Document(docx_path)
    table_count = len(doc.tables)

    if table_count == 0:
        print(f"  [SKIP] No tables: {os.path.basename(docx_path)}")
        return True

    for table in doc.tables:
        set_table_border_and_width(table)

    doc.save(docx_path)
    print(f"  [OK] {os.path.basename(docx_path)} - {table_count} table done")
    return True

if __name__ == "__main__":
    # Script dir
    script_dir = os.path.dirname(os.path.abspath(__file__))

    # change your docs files
    docx_files = [
        os.path.join(script_dir, "MIGRACIOS-TERV-HU712SQLDB.docx"),
        os.path.join(script_dir, "MIGRACIOS-TERV-HU712SQLDB-Rovid.docx"),
        os.path.join(script_dir, "SourceAssessment_20260119_184841.docx"),
        os.path.join(script_dir, "DNS-SWITCH-STRATEGY.docx"),
    ]

    print("Tables...")
    print()

    for docx_file in docx_files:
        process_docx(docx_file)

    print()
    print("Done!")
