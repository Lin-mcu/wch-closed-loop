# Custom verifier contract (`serial.verifier = "custom"`)

Use a custom verifier when the firmware under test does not print the built-in `[LED]` / `[DATA]`
protocol, or when acceptance needs project-specific checks (registers, protocols, timing, etc.).

1. In the project profile set:
   ```json
   "serial": {
     "enabled": true,
     "port": "COM4", "baud": 115200, "seconds": 6.5,
     "verifier": "custom",
     "custom_verifier": "tools\\my_verifier.py",
     "custom_args": []
   }
   ```
   `custom_verifier` is resolved relative to the project directory (or may be absolute).

2. `closed_loop.ps1` runs the reset command first (synchronous `wlink reset quit` when
   `reset.mode = "wlink_reset_quit"`, or `reset.custom_cmd` when `reset.mode = "custom"`), then invokes:
   ```
   python "<custom_verifier>" --port <port> --baud <baud> --seconds <seconds> --out-dir "<run>\serial" [custom_args...]
   ```
   Environment variables available to the verifier:
   - `WCH_LOOP_RUN_DIR`   run directory (`...\reports\runs\<stamp>_<runid>`)
   - `WCH_LOOP_PROJECT_DIR` project directory
   - `WCH_LOOP_WLINK`     resolved wlink.exe path (may be empty)
   - `WCH_LOOP_BIN`       build output path (set during flash/verify steps)

3. The verifier must write `<out-dir>\verify.json` (UTF-8) with at least:
   ```json
   {
     "schema_version": 1,
     "verdict": "PASS",
     "problems": [],
     "evidence": { "anything": "you want shown in run.json" }
   }
   ```
   - `verdict`: `"PASS"`, `"FAIL"` or `"MANUAL"` (human confirmation required; never counted as PASS).
   - exit code: `0` for PASS/MANUAL, `1` for FAIL, anything else for verifier errors.
   - If `verify.json` is missing or invalid the step fails even when the exit code is 0.

4. If the verifier needs to open the serial port before the MCU resets (for example to capture a boot
   banner), it can trigger the reset itself after opening the port using `WCH_LOOP_WLINK`; in that case
   set `reset.mode = "none"` in the profile so `closed_loop.ps1` does not reset before starting you.

See `custom_verifier_example.py` for a minimal template.
