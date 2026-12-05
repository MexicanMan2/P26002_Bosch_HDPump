(********************************************************************************
 * FUNCTION_BLOCK: FB_PT1_Filter
 *
 * Beschreibung:
 *   Exponentieller Tiefpassfilter 1. Ordnung (PT1-Glaettung) fuer pulsierende
 *   oder verrauschte Messsignale (z. B. Druck-Istwerte vor einem PID-Regler).
 *
 *   Formel:
 *     y[k] = y[k-1] + (rCycleTime / (rFilterTime + rCycleTime)) * (rInput - y[k-1])
 *
 *   Hinweise:
 *     - Bei rFilterTime <= 0.0 wird das Signal ungefiltert durchgereicht (Bypass).
 *     - Beim ersten Aufruf (oder bReset = TRUE) wird stossfrei auf rInput initialisiert.
 ********************************************************************************)
FUNCTION_BLOCK FB_PT1_Filter
VAR_INPUT
	rInput      : REAL := 0.0;   (* Ungefiltertes Eingangssignal *)
	rFilterTime : REAL := 0.3;   (* Filterzeitkonstante Tf in Sekunden (0.0 = Bypass) *)
	rCycleTime  : REAL := 0.1;   (* Task-Zykluszeit Ts in Sekunden (z. B. 0.1 fuer 100 ms) *)
	bReset      : BOOL := FALSE; (* TRUE = Filter stossfrei auf aktuellen rInput setzen *)
END_VAR

VAR_OUTPUT
	rOutput     : REAL := 0.0;   (* Geglaettetes Ausgangssignal *)
END_VAR

VAR
	bInit       : BOOL := FALSE;
	rAlpha      : REAL := 1.0;
END_VAR

IF (NOT bInit) OR bReset OR (rFilterTime <= 0.0) OR (rCycleTime <= 0.0) THEN
	rOutput := rInput;
	bInit   := TRUE;
	RETURN;
END_IF;

rAlpha  := rCycleTime / (rFilterTime + rCycleTime);
rOutput := rOutput + rAlpha * (rInput - rOutput);

END_FUNCTION_BLOCK
