@echo off
REM ============================================
REM Generate DOCX files from Markdown
REM + Add table borders with Python
REM ============================================

cd /d "%~dp0"

echo ============================================
echo  DOCX Generator + Table Borders
echo ============================================
echo.

echo [1/11] Generating: MIGRATION-PLAN-HU712SQLDB.docx
pandoc "MIGRATION-PLAN-HU712SQLDB.md" -o "MIGRATION-PLAN-HU712SQLDB.docx" --from=gfm+pipe_tables --to=docx
if %errorlevel%==0 (echo       OK) else (echo       FAILED & goto :error)

echo [2/11] Generating: MIGRATION-PLAN-HU712SQLDB-Brief.docx
pandoc "MIGRATION-PLAN-HU712SQLDB-Brief.md" -o "MIGRATION-PLAN-HU712SQLDB-Brief.docx" --from=gfm+pipe_tables --to=docx
if %errorlevel%==0 (echo       OK) else (echo       FAILED & goto :error)

echo [3/11] Generating: SourceAssessment.docx
pandoc "SourceAssessment_20260119_184841.md" -o "SourceAssessment_20260119_184841.docx" --from=gfm+pipe_tables --to=docx
if %errorlevel%==0 (echo       OK) else (echo       FAILED & goto :error)

echo [4/11] Generating: DNS-SWITCH-STRATEGY.docx
pandoc "DNS-SWITCH-STRATEGY.md" -o "DNS-SWITCH-STRATEGY.docx" --from=gfm+pipe_tables --to=docx
if %errorlevel%==0 (echo       OK) else (echo       FAILED & goto :error)

echo [5/11] Generating: FAILOVER-RUNBOOK-Planned.docx
pandoc "PHASE4-Runbooks\FAILOVER-RUNBOOK-Planned.md" -o "FAILOVER-RUNBOOK-Planned.docx" --from=gfm+pipe_tables --to=docx
if %errorlevel%==0 (echo       OK) else (echo       FAILED & goto :error)

echo [6/11] Generating: FAILOVER-RUNBOOK-Emergency.docx
pandoc "PHASE4-Runbooks\FAILOVER-RUNBOOK-Emergency.md" -o "FAILOVER-RUNBOOK-Emergency.docx" --from=gfm+pipe_tables --to=docx
if %errorlevel%==0 (echo       OK) else (echo       FAILED & goto :error)

echo [7/11] Generating: MAINTENANCE-RUNBOOK-Patching.docx
pandoc "PHASE4-Runbooks\MAINTENANCE-RUNBOOK-Patching.md" -o "MAINTENANCE-RUNBOOK-Patching.docx" --from=gfm+pipe_tables --to=docx
if %errorlevel%==0 (echo       OK) else (echo       FAILED & goto :error)

echo [8/11] Generating: TROUBLESHOOTING-GUIDE.docx
pandoc "PHASE4-Runbooks\TROUBLESHOOTING-GUIDE.md" -o "TROUBLESHOOTING-GUIDE.docx" --from=gfm+pipe_tables --to=docx
if %errorlevel%==0 (echo       OK) else (echo       FAILED & goto :error)

echo [9/11] Generating: FAILOVER-TEST-REPORT-Blank.docx
pandoc "FAILOVER-TEST-REPORT-Blank.md" -o "FAILOVER-TEST-REPORT-Blank.docx" --from=gfm+pipe_tables --to=docx
if %errorlevel%==0 (echo       OK) else (echo       FAILED & goto :error)

echo [10/11] Generating: PERFORMANCE-BASELINE-Template.docx
pandoc "PHASE4-Runbooks\PERFORMANCE-BASELINE-Template.md" -o "PERFORMANCE-BASELINE-Template.docx" --from=gfm+pipe_tables --to=docx
if %errorlevel%==0 (echo       OK) else (echo       FAILED & goto :error)

echo [11/11] Adding table borders...
python add_table_borders.py
if %errorlevel%==0 (echo       OK) else (echo       FAILED - python-docx installed?)

echo.
echo ============================================
echo  Done! (11 files processed)
echo ============================================
pause
exit /b 0

:error
echo.
echo [ERROR] Something went wrong!
pause
exit /b 1
