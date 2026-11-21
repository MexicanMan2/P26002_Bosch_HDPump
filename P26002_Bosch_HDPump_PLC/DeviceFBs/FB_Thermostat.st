FUNCTION_BLOCK FB_Thermostat
VAR_INPUT
	ActualTemperature : REAL := 0.0; (* Aktuelle Kraftstoff-Isttemperatur [°C] *)
END_VAR

VAR_OUTPUT
	HW_AO_Setpoint  : DINT;
	HW_DO_EnableFan : BOOL; (* Externer Kuehlluefter auf %QX4.5, darf nachlaufen *)
END_VAR

VAR_IN_OUT
	fbIO_Thermostat : Thermostat;
END_VAR

VAR
	bRunning   : BOOL := FALSE;
	bFanActive : BOOL := FALSE;
END_VAR

(* 1. Toleranz aus Config uebernehmen *)
IF fbIO_Thermostat.Config.SV_tolerance > 0.0 THEN
	fbIO_Thermostat.SV_tolerance := fbIO_Thermostat.Config.SV_tolerance;
ELSE
	fbIO_Thermostat.SV_tolerance := 0.5;
END_IF;

(* 1b. Istwert uebernehmen & Toleranzvergleich (immer aktiv, auch im Standby!) *)
fbIO_Thermostat.temp_internal := ActualTemperature;
fbIO_Thermostat.SVreached     := (ABS(ActualTemperature - fbIO_Thermostat.target_setpoint) <= fbIO_Thermostat.SV_tolerance);

(* 1c. Externer Luefter mit Hysterese (vor Enable-Gate -> Nachlauf im Standby erlaubt) *)
IF ActualTemperature >= (fbIO_Thermostat.target_setpoint + fbIO_Thermostat.Config.fan_on_offset) THEN
	bFanActive := TRUE;
ELSIF ActualTemperature <= (fbIO_Thermostat.target_setpoint + fbIO_Thermostat.Config.fan_off_offset) THEN
	bFanActive := FALSE;
END_IF;

HW_DO_EnableFan            := bFanActive;
fbIO_Thermostat.fan_active := bFanActive;

(* 2. ENABLE GATE *)
IF NOT fbIO_Thermostat.enable THEN
	bRunning                       := FALSE;
	HW_AO_Setpoint                 := 0;
	fbIO_Thermostat.control_active := FALSE;
	RETURN;
END_IF;

(* 3. Einheitliches, stopp-dominantes Start/Stopp-Handling *)
IF fbIO_Thermostat.stop THEN
	bRunning              := FALSE;
	fbIO_Thermostat.start := FALSE;
	fbIO_Thermostat.stop  := FALSE;
ELSIF fbIO_Thermostat.start THEN
	bRunning              := TRUE;
	fbIO_Thermostat.start := FALSE;
END_IF;

(* 4. Sollwert Temperatur pruefen *)
fbIO_Thermostat.SVaccepted := INRANGE(
	Lower := fbIO_Thermostat.Config.min_value,
	Value := fbIO_Thermostat.target_setpoint,
	Upper := fbIO_Thermostat.Config.max_value
);

(* 5. Sollwert-Ausgabe an Klemme %QD3.10 *)
IF bRunning THEN
	fbIO_Thermostat.control_active := TRUE;
	IF fbIO_Thermostat.SVaccepted THEN
		fbIO_Thermostat.act_setpoint := fbIO_Thermostat.target_setpoint;
		HW_AO_Setpoint := REAL_TO_DINT(FUN_ScaleRaw_to_Value(
			RawValue   := fbIO_Thermostat.act_setpoint,
			ScaledLow  := 0,
			ScaledHigh := 65535,
			RawLow     := fbIO_Thermostat.Config.min_value,
			RawHigh    := fbIO_Thermostat.Config.max_value
		));
	END_IF;
ELSE
	HW_AO_Setpoint                 := 0;
	fbIO_Thermostat.control_active := FALSE;
END_IF;

END_FUNCTION_BLOCK
