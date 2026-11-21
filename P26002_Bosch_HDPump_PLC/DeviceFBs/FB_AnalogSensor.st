FUNCTION_BLOCK FB_AnalogSensor
VAR_IN_OUT
	Device : Sensor;                     (* Datenstruktur aus Sensor.dt *)
END_VAR

VAR_INPUT
	RawInput      : DINT;                (* Rohwert aus der Klemme (z.B. ST_TI4_5) *)
	DefaultName   : STRING(30) := '';    (* z.B. 'Ti_4_5' *)
	DefaultUnit   : STRING(10) := '°C';  (* z.B. '°C', 'bar', '% UEG', 'µS/cm' *)
	IsTemperature : BOOL := FALSE;       (* TRUE: Kelvin-Zehntel -> °C, FALSE: lineare Skalierung *)

	(* Parameter für lineare Skalierung (nur wenn IsTemperature = FALSE) *)
	ScaledMin     : REAL := 0.0;         (* Physikalisch min *)
	ScaledMax     : REAL := 100.0;       (* Physikalisch max *)
	RawMin        : REAL := 0.0;         (* Rohwert min (z.B. 0 oder 4 mA) *)
	RawMax        : REAL := 65535.0;     (* Rohwert max *)

	(* Grenzen & Alarme *)
	AlarmHigh     : REAL := 9999.0;      (* Alarm-Obergrenze *)
	AlarmLow      : REAL := -9999.0;     (* Alarm-Untergrenze *)
	WireBreakRaw  : DINT := -32000;      (* Rohwert-Schwelle für Drahtbruch/Kurzschluss *)
END_VAR

VAR_OUTPUT
	AlarmHighTriggered : BOOL;
	AlarmLowTriggered  : BOOL;
	WireBreak          : BOOL;
END_VAR

VAR
	display_name   : STRING(30);
	calc_val       : REAL;
END_VAR

(* 1. Namens- und Einheiten-Handling *)
IF Device.config.name = '' THEN
	Device.config.name := DefaultName;
END_IF;

IF Device.config.name <> '' THEN
	display_name := Device.config.name;
ELSE
	display_name := 'Sensor';
END_IF;

IF Device.config.unit = '' THEN
	Device.config.unit := DefaultUnit;
END_IF;

(* 2. Drahtbruch-Prüfung *)
WireBreak := (RawInput < WireBreakRaw);
Device.wire_break := WireBreak;

IF WireBreak THEN
	Device.status_msg  := CONCAT(display_name, ': Drahtbruch / Fehler!');
	Device.alarm_high  := FALSE;
	Device.alarm_low   := FALSE;
	AlarmHighTriggered := FALSE;
	AlarmLowTriggered  := FALSE;
	RETURN;
END_IF;

(* 3. Messwert-Umrechnung *)
IF IsTemperature THEN
	(* Kelvin-Zehntel der Bachmann AIO216 nach Grad Celsius *)
	calc_val := FUN_CON_Traw_TO_TCreal(RawInput);
ELSE
	(* Lineare Skalierung über Hilfsfunktion *)
	calc_val := FUN_ScaleRaw_to_Value(
		RawValue   := DINT_TO_REAL(RawInput),
		ScaledLow  := ScaledMin,
		ScaledHigh := ScaledMax,
		RawLow     := RawMin,
		RawHigh    := RawMax
	);
END_IF;

Device.value := calc_val;

(* 4. Grenzwertüberwachung *)
AlarmHighTriggered := (Device.value >= AlarmHigh);
AlarmLowTriggered  := (Device.value <= AlarmLow);
Device.alarm_high  := AlarmHighTriggered;
Device.alarm_low   := AlarmLowTriggered;

(* 5. Diagnose-Text *)
IF AlarmHighTriggered THEN
	Device.status_msg := CONCAT(display_name, ': Grenzwert HOCH überschritten!');
ELSIF AlarmLowTriggered THEN
	Device.status_msg := CONCAT(display_name, ': Grenzwert TIEF unterschritten!');
ELSE
	Device.status_msg := CONCAT(display_name, ': OK');
END_IF;

END_FUNCTION_BLOCK
