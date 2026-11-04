(******************************************************************************
 * FUNCTION_BLOCK: FB_SignalLights
 *
 * Beschreibung:
 *   Zentrale Ampel- und Statusleuchten-Ansteuerung für den Prüfstand.
 *   Kombiniert Systemzustände, Alarme und Warnungen mit einem symmetrischen
 *   1-Hz-Blinktakt und spiegelt die Zustände direkt in UserOutput (HMI)
 *   sowie auf optionale digitale Hardwareausgänge.
 ******************************************************************************)
FUNCTION_BLOCK FB_SignalLights
VAR_INPUT
	State        : state_system;
	Alarm        : BOOL;
	Warning      : BOOL;
	PeriodTime   : TIME := T#1s;
END_VAR

VAR_OUTPUT
	HwOut_Red    : BOOL;
	HwOut_Yellow : BOOL;
	HwOut_Green  : BOOL;
	HwOut_Blue   : BOOL;
END_VAR

VAR_IN_OUT
	UserOut      : UserOutput;
END_VAR

VAR
	fbBlink      : FB_BlinkTakt;
	BlinkBit     : BOOL;
END_VAR

(* 1. 1-Hz-Blinktakt generieren *)
fbBlink(IN_period := PeriodTime, Out_BlinkTakt => BlinkBit);

(* 2. Alle Ausgänge vorinitialisieren *)
UserOut.Ampel_rot         := FALSE;
UserOut.Ampel_rot_blink   := FALSE;
UserOut.Ampel_gelb        := FALSE;
UserOut.Ampel_gelb_blink  := FALSE;
UserOut.Ampel_gruen       := FALSE;
UserOut.Ampel_gruen_blink := FALSE;
UserOut.Ampel_blau        := FALSE;
UserOut.Ampel_blau_blink  := FALSE;

(* 3. Signallampen nach Systemzustand ansteuern *)
CASE State OF
	SYS_STANDBY: (* 0 *)
		UserOut.Ampel_gruen := TRUE;

	SYS_ERROR: (* 1 *)
		IF Alarm THEN
			UserOut.Ampel_rot_blink := TRUE;
			UserOut.Ampel_rot       := BlinkBit;
		ELSE
			UserOut.Ampel_rot       := TRUE;
		END_IF;

	SYS_AUTO_BUSY: (* 2 *)
		UserOut.Ampel_gelb_blink := TRUE;
		UserOut.Ampel_gelb       := BlinkBit;

	SYS_AUTO_READY: (* 3 *)
		UserOut.Ampel_gelb       := TRUE;

	SYS_MANUAL: (* 4 *)
		UserOut.Ampel_blau       := TRUE;
ELSE
	UserOut.Ampel_rot := TRUE;
END_CASE;

(* 4. Warnungsüberlagerung: Gelb blinkt zusätzlich im Standby/Bereit *)
IF Warning AND State <> SYS_ERROR THEN
	UserOut.Ampel_gelb_blink := TRUE;
	UserOut.Ampel_gelb       := BlinkBit;
END_IF;

(* 5. Hardware-Ausgänge abbilden *)
HwOut_Red    := UserOut.Ampel_rot;
HwOut_Yellow := UserOut.Ampel_gelb;
HwOut_Green  := UserOut.Ampel_gruen;
HwOut_Blue   := UserOut.Ampel_blau;

END_FUNCTION_BLOCK
