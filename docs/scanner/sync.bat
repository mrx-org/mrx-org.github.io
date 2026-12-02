@echo off
:: mrx sync - runs on the scanner PC, next to the Pulseq interpreter.
:: See docs/scan/scanner-setup.md in the mcp-gateway repo.
::
:: Every round (about 3 s):
::   1. inbox  : every .seq in V:\inbox (oldest name first) is copied to the
::               scanner's dated folder, appended to control.txt in front of the
::               trailing "wait", and moved to V:\measurement\<date> as a record.
::   2. results: for every .seq line of control.txt below the scanner's
::               measurement folder, its results are looked for by path (so a
::               job measured past midnight is found in its own day's folder).
::               The sequence leaves only the signal <name>.seq.npy next to the
::               .seq, everything else in sync\ beside it, so the folder stays
::               easy to read; the share gets the same layout. A set is moved
::               once its sync\<name>.seq.done is there, to the same relative
::               path on the share: <name>.seq.npy and sync\<name>.seq.scans.npy
::               first, sync\<name>.seq.done last. A set on the share is
::               complete once its .seq.done is.
::               A <name>.seq.error (the sequence could not measure the job) is
::               moved on its own, at once, to sync\: a .done may follow much
::               later or never. A set or .error whose name is already on the
::               share is moved to sync\ as <name>.seq.dup-<n>.* and reported.
::   3. status : control.txt, position.txt and a heartbeat are copied to
::               V:\status, so the PC with the script knows what the scanner does.
::
:: Stop with CTRL+C, start again whenever: it carries on where it was.
:: control.txt and position.txt are kept as they are (only created if missing,
:: and a trailing "wait" added if the last line is not one), so the jobs not
:: yet read are still measured and the last measured job's data is still
:: collected. At start it shows the position and the lines not yet read.
::
:: Usage: sync.bat [share] [pulseq folder] [--reset]
::   share         : the share as the scanner PC sees it        (generic default V:)
::   pulseq folder : the interpreter's folder, with seq-files\measurement and
::                   control below it  (generic default: the Siemens CustomerSeq\pulseq)
::   --reset       : the old fresh start: control.txt is archived and starts
::                   again as "wait" with position 0. Lines not yet read are
::                   dropped, and the data of the job measured last is never
::                   collected. Only with the interpreter stopped. Not remembered.
:: What is given is remembered in the user environment variables MRX_SYNC_SHARE
:: and MRX_SYNC_PULSEQ and used on the next start. Order: argument, variable,
:: generic default. At start it prints the command with every setting typed in.

setlocal EnableExtensions DisableDelayedExpansion
title mrx sync

:: --- Arguments: two paths in this order, --reset anywhere ------------------
:: (No parenthesized blocks: a ")" in a path would end them.)
set "ARG1="
set "ARG2="
set "RESET="
:args
if "%~1"=="" goto args_done
if /i "%~1"=="--reset" goto arg_reset
if not defined ARG1 goto arg_first
set "ARG2=%~1"
goto arg_next
:arg_first
set "ARG1=%~1"
goto arg_next
:arg_reset
set "RESET=1"
:arg_next
shift
goto args
:args_done

:: --- Paths ------------------------------------------------------------------
set "SHARE=V:"
set "SHARE_FROM=the generic default, nothing remembered in MRX_SYNC_SHARE yet"
if defined MRX_SYNC_SHARE set "SHARE=%MRX_SYNC_SHARE%"
if defined MRX_SYNC_SHARE set "SHARE_FROM=remembered in MRX_SYNC_SHARE"
if defined ARG1 set "SHARE=%ARG1%"
if defined ARG1 set "SHARE_FROM=given as the 1st argument"
if "%SHARE:~-1%"=="\" set "SHARE=%SHARE:~0,-1%"
set "PULSEQ=C:\ProgramData\Siemens\Numaris\MriCustomer\CustomerSeq\pulseq"
set "PULSEQ_FROM=the generic default, nothing remembered in MRX_SYNC_PULSEQ yet"
if defined MRX_SYNC_PULSEQ set "PULSEQ=%MRX_SYNC_PULSEQ%"
if defined MRX_SYNC_PULSEQ set "PULSEQ_FROM=remembered in MRX_SYNC_PULSEQ"
if defined ARG2 set "PULSEQ=%ARG2%"
if defined ARG2 set "PULSEQ_FROM=given as the 2nd argument"
if "%PULSEQ:~-1%"=="\" set "PULSEQ=%PULSEQ:~0,-1%"

:: No parentheses around paths here: a ")" in a path would end the block
if not exist "%SHARE%\" goto no_share
if not exist "%PULSEQ%\control\" goto no_pulseq
:: Remember what worked for the next start (setx: new consoles see it)
if /i not "%MRX_SYNC_SHARE%"=="%SHARE%" setx MRX_SYNC_SHARE "%SHARE%" >nul
if /i not "%MRX_SYNC_PULSEQ%"=="%PULSEQ%" setx MRX_SYNC_PULSEQ "%PULSEQ%" >nul
set "COMMAND=sync.bat "%SHARE%" "%PULSEQ%""
echo.
echo Next time, the same settings are:
echo   %COMMAND%
echo.

set "INBOX=%SHARE%\inbox"
set "STATUS=%SHARE%\status"
set "NET_ROOT=%SHARE%\measurement"
set "HOST_ROOT=%PULSEQ%\seq-files\measurement"
set "HOST_CONTROL=%PULSEQ%\control"
set "CONTROL=%HOST_CONTROL%\control.txt"
set "POSITION=%HOST_CONTROL%\position.txt"
:: Data the sequence could not give to any line (ExportedData.unassigned.*):
:: reported, never collected
set "HOST_DATA=%PULSEQ%\data"
set "UNASSIGNED_SEEN="

:: --- Start: carry on (or --reset) ----------------------------------------
for /f %%i in ('powershell -NoProfile -Command "Get-Date -Format yyyyMMdd-HHmmss"') do set "RUN=%%i"
for %%d in ("%INBOX%" "%STATUS%" "%NET_ROOT%" "%HOST_CONTROL%\archive") do if not exist "%%~d" mkdir "%%~d"
set "BEAT=0"
if defined RESET goto start_reset

:: Carry on: control.txt and position.txt stay as they are
if exist "%CONTROL%" goto start_control_ok
> "%CONTROL%" echo wait
call :log no control.txt: created one with "wait"
:start_control_ok
if not exist "%CONTROL%" goto start_failed
if exist "%POSITION%" goto start_position_ok
echo 0 > "%POSITION%"
call :log no position.txt: created one with 0
:start_position_ok
call :control_lines
if /i "%LAST%"=="wait" goto start_wait_ok
:: Append a "wait" without touching the other lines (the interpreter counts them)
> "%CONTROL%.tmp" (
    for /f "tokens=1* delims=:" %%a in ('findstr /n "^" "%CONTROL%"') do echo(%%b
    echo wait
)
move /Y "%CONTROL%.tmp" "%CONTROL%" >nul
call :log the last line of control.txt was not "wait": appended one
call :control_lines
:start_wait_ok
set "POS="
set /p POS=<"%POSITION%"
set /a POS=POS+0
set /a WAIT_INDEX=LINES-1
if %POS% gtr %WAIT_INDEX% goto start_position_ahead
set /a UNREAD=WAIT_INDEX-POS
call :log started, run %RUN%, carrying on: position %POS%, %UNREAD% line(s) of control.txt not read yet
for /f "tokens=1* delims=:" %%a in ('findstr /n "^" "%CONTROL%"') do if %%a gtr %POS% if %%a lss %LINES% call :log   not read yet, line %%a: %%b
goto start_done

:start_position_ahead
call :log started, run %RUN%, carrying on: position %POS%
call :log WARNING: position %POS% is past the last line of control.txt (the "wait" is line %LINES%, index %WAIT_INDEX%).
call :log WARNING: changed by hand? Not corrected. Jobs scheduled now are not measured until position.txt is set right.
goto start_done

:start_reset
echo.
echo ============================================================================
echo  --reset: control.txt is archived and starts again as "wait", position 0.
echo  Lines not read yet are dropped; the job measured last never gets its data.
echo ============================================================================
echo.
if exist "%CONTROL%" copy /Y "%CONTROL%" "%HOST_CONTROL%\archive\control-%RUN%.txt" >nul
:: control.txt first: a position of 0 with the old list would measure it again
> "%CONTROL%" echo wait
echo 0 > "%POSITION%"
call :log started, run %RUN%, --reset: control.txt reset (old one in %HOST_CONTROL%\archive)

:start_done
call :log same settings next time: %COMMAND%

:loop
:: The date is taken every round, so a session that runs past midnight
:: carries on in the new day's folder.
for /f %%i in ('powershell -NoProfile -Command "Get-Date -Format yyyyMMdd"') do set "TODAY=%%i"
set "HOST_DAY=%HOST_ROOT%\%TODAY%"
set "NET_DAY=%NET_ROOT%\%TODAY%"
if not exist "%HOST_DAY%" mkdir "%HOST_DAY%"
if not exist "%NET_DAY%" mkdir "%NET_DAY%"

:: 1) Inbox -> scanner, in name order (the script names files by drop time)
for /f "delims=" %%F in ('dir /b /a-d /on "%INBOX%\*.seq" 2^>nul') do call :schedule "%%F"

:: 2) Results -> share, by the paths in control.txt
call :collect
call :unassigned

:: 3) Status for the script
set /a BEAT+=1
call :publish "%CONTROL%" control.txt
call :publish "%POSITION%" position.txt
> "%STATUS%\heartbeat.txt.tmp" echo %RUN% %BEAT% %TODAY%
move /Y "%STATUS%\heartbeat.txt.tmp" "%STATUS%\heartbeat.txt" >nul

timeout /t 2 /nobreak >nul
goto loop


:: --- Subroutines -------------------------------------------------------------

:schedule
:: %1: file name in the inbox
set "NAME=%~1"
:: Already in control.txt (sync was stopped between appending and moving)?
:: Then only finish the move, never append twice.
findstr /I /L /C:"%NAME%" "%CONTROL%" >nul && goto schedule_done
copy /Y "%INBOX%\%NAME%" "%HOST_DAY%\%NAME%" >nul || (call :log could not copy %NAME% to the scanner & exit /b)
call :append "%HOST_DAY%\%NAME%"
call :log scheduled %NAME%
:schedule_done
move /Y "%INBOX%\%NAME%" "%NET_DAY%\%NAME%" >nul
exit /b

:append
:: %1: path to put in front of the trailing "wait". Every other line stays
:: exactly as it is (blank ones too): the interpreter counts lines.
set "N=0"
for /f %%n in ('type "%CONTROL%" ^| find /c /v ""') do set "N=%%n"
> "%CONTROL%.tmp" (
    for /f "tokens=1* delims=:" %%a in ('findstr /n "^" "%CONTROL%"') do (
        if %%a lss %N% (
            echo(%%b
        ) else if /i not "%%b"=="wait" (
            echo(%%b
        )
    )
    echo(%~1
    echo wait
)
move /Y "%CONTROL%.tmp" "%CONTROL%" >nul
exit /b

:collect
:: Looks next to every .seq of control.txt below the scanner's measurement
:: folder for its results, and moves them to the same relative path on the
:: share. Lines read long ago cost one "if exist" each.
:: (eol=| : a line starting with ";" is read too)
set "SRC=%HOST_ROOT%"
set "DST=%NET_ROOT%"
for /f "usebackq eol=| delims=" %%L in ("%CONTROL%") do call :collect_path "%%L"
exit /b

:collect_path
:: %1: one line of control.txt. Not a .seq, or not below HOST_ROOT: skipped.
if /i not "%~x1"==".seq" exit /b
set "P=%~1"
call set "REST=%%P:%HOST_ROOT%\=%%"
if "%REST%"=="%P%" exit /b
:: The job's files in sync\ next to its .seq
set "PS=%~dp1sync\%~nx1"
:: The .error on its own and at once (*.error.part is still being written)
if exist "%PS%.error" call :collect_error "%PS%.error"
if exist "%PS%.done" call :collect_set "%PS%.done"
:: A duplicate renamed on the scanner whose move stopped halfway
for %%D in ("%PS%.dup-*.done") do call :collect_set "%%~fD" dup
exit /b

:collect_set
:: %1: sync\<name>.seq.done on the scanner, %2: "dup" for a duplicate. Moves
:: <name>.seq.npy (next to the .seq on the scanner) next to the .seq on the
:: share (a duplicate's into sync\) and sync\<name>.seq.scans.npy into sync\
:: (a job without ADCs has neither), then the .done into sync\. Anything that
:: fails is tried again next round: the .done stays on the scanner until it is
:: on the share.
:: Gone already (moved earlier in this round: the same path twice in control.txt)
if not exist "%~1" exit /b
set "SET_NAME=%~n1"
:: On the scanner: sync\ (SYNC_DIR) and the folder of the .seq above it (SEQ_DIR)
set "SYNC_DIR=%~dp1"
for %%Q in ("%~dp1.") do set "SEQ_DIR=%%~dpQ"
call set "T_DIR=%%SEQ_DIR:%SRC%=%DST%%%"
:: sync\ next to the .seq on the share, and the set's name there
set "T_SYNC=%T_DIR%sync"
set "S=%T_DIR%sync\%SET_NAME%"
set "SIGNAL_DIR=%T_DIR:~0,-1%"
if /i "%~2"=="dup" set "SIGNAL_DIR=%T_SYNC%"
set "STATUS_WORD=?"
for /f "usebackq tokens=1,2" %%a in ("%~1") do if /i "%%a"=="status" set "STATUS_WORD=%%b"
:: Already on the share: the same file was scheduled twice. Kept, as a
:: duplicate (see collect_set_duplicate).
:: (No parenthesized blocks below: a ")" in a name would end them.)
if exist "%S%.done" goto collect_set_duplicate
if not exist "%T_SYNC%" mkdir "%T_SYNC%"
robocopy "%SEQ_DIR:~0,-1%" "%SIGNAL_DIR%" "%SET_NAME%.npy" /MOV /IS /Z /R:2 /W:2 /NJH /NJS /NDL /NFL /NP >nul
if errorlevel 8 goto collect_set_failed
robocopy "%SYNC_DIR:~0,-1%" "%T_SYNC%" "%SET_NAME%.scans.npy" /MOV /IS /Z /R:2 /W:2 /NJH /NJS /NDL /NFL /NP >nul
if errorlevel 8 goto collect_set_failed
if exist "%SEQ_DIR%%SET_NAME%.npy" goto collect_set_wait
if exist "%SYNC_DIR%%SET_NAME%.scans.npy" goto collect_set_wait
:: The .done last, under a temporary name, so the script never reads half of it
copy /Y "%~1" "%S%.done.tmp" >nul 2>&1 || goto collect_set_wait
move /Y "%S%.done.tmp" "%S%.done" >nul || goto collect_set_wait
del /F /Q "%~1" 2>nul
call :log result %SET_NAME% (%STATUS_WORD%)
exit /b
:collect_set_wait
call :log %SET_NAME% not completely on the share yet, trying again next round
exit /b
:collect_set_failed
call :log copying %SET_NAME% to the share failed, trying again next round
exit /b
:collect_set_duplicate
:: Renamed on the scanner to <name>.seq.dup-<n>.*, each file where it is,
:: with the first <n> free on both sides, the .done last, and then collected
:: under that name, all of it into sync\ on the share. If this stops halfway,
:: the renamed set is taken up again next round.
set /a N=0
:collect_set_dup_next
set /a N+=1
if exist "%S%.dup-%N%.done" goto collect_set_dup_next
if exist "%SYNC_DIR%%SET_NAME%.dup-%N%.done" goto collect_set_dup_next
ren "%SEQ_DIR%%SET_NAME%.npy" "%SET_NAME%.dup-%N%.npy" 2>nul
ren "%SYNC_DIR%%SET_NAME%.scans.npy" "%SET_NAME%.dup-%N%.scans.npy" 2>nul
ren "%~1" "%SET_NAME%.dup-%N%.done" || goto collect_set_wait
call :log %SET_NAME% is already on the share: scheduled twice, this one goes there as %SET_NAME%.dup-%N%
call :collect_set "%SYNC_DIR%%SET_NAME%.dup-%N%.done" dup
exit /b

:collect_error
:: %1: sync\<name>.seq.error on the scanner: the sequence did not measure the
:: job (load_failed, handover_failed). Copied as .tmp to the same place on the
:: share, renamed, then deleted on the scanner. One already on the share goes
:: there as sync\<name>.seq.dup-<n>.error.
:: (No parenthesized blocks: a ")" in a name would end them.)
:: Gone already (moved earlier in this round: the same path twice in control.txt)
if not exist "%~1" exit /b
set "E=%~1"
set "E_NAME=%~n1"
call set "T=%%E:%SRC%=%DST%%%"
for %%T in ("%T%") do set "T_DIR=%%~dpT"
set "T_BASE=%T:~0,-6%"
if not exist "%T%" goto collect_error_copy
set /a N=0
:collect_error_dup_next
set /a N+=1
if exist "%T_BASE%.dup-%N%.error" goto collect_error_dup_next
set "T=%T_BASE%.dup-%N%.error"
call :log %E_NAME%.error is already on the share: scheduled twice, this one goes there as %E_NAME%.dup-%N%.error
:collect_error_copy
if not exist "%T_DIR%" mkdir "%T_DIR%"
copy /Y "%E%" "%T%.tmp" >nul 2>&1 || goto collect_error_failed
move /Y "%T%.tmp" "%T%" >nul || goto collect_error_failed
del /F /Q "%E%" 2>nul
call :log %E_NAME% was not measured, the reason is in its .error on the share
exit /b
:collect_error_failed
call :log copying %E_NAME%.error to the share failed, trying again next round
exit /b

:unassigned
:: Reports ExportedData.unassigned.* in the interpreter's data folder once:
:: data the sequence could not give to any line (a measurement repeated after
:: a timeout, a manual one). It is not collected.
:: No parentheses around paths here: a ")" in a path would end the block
if not exist "%HOST_DATA%\ExportedData.unassigned.*" set "UNASSIGNED_SEEN="
if not exist "%HOST_DATA%\ExportedData.unassigned.*" exit /b
if defined UNASSIGNED_SEEN exit /b
set "UNASSIGNED_SEEN=1"
call :log data that belongs to no job is in %HOST_DATA%: ExportedData.unassigned.*, not collected
exit /b

:control_lines
:: LINES: the number of lines of control.txt, LAST: the last one
set "LINES=0"
set "LAST="
for /f "tokens=1* delims=:" %%a in ('findstr /n "^" "%CONTROL%"') do set "LINES=%%a" & set "LAST=%%b"
exit /b

:publish
:: %1: file to copy, %2: name in the status folder. Copied, then renamed, so
:: the script never reads half a file.
copy /Y "%~1" "%STATUS%\%~2.tmp" >nul 2>&1 && move /Y "%STATUS%\%~2.tmp" "%STATUS%\%~2" >nul
exit /b

:log
echo [%date% %time:~0,8%] %*
>> "%STATUS%\sync.log" echo [%date% %time:~0,8%] %*
exit /b

:start_failed
echo Could not create %CONTROL%
pause
exit /b 1

:no_share
echo Share not found: %SHARE%
echo The share is %SHARE_FROM%.
echo Start it as: sync.bat ^<share^> [pulseq folder]   - both are remembered.
pause
exit /b 1

:no_pulseq
echo No control folder in the Pulseq folder %PULSEQ%
echo The Pulseq folder is %PULSEQ_FROM%.
echo Start it as: sync.bat ^<share^> ^<pulseq folder^>   - both are remembered.
pause
exit /b 1
