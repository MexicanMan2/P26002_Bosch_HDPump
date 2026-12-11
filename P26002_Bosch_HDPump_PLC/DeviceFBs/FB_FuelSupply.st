FUNCTION_BLOCK FB_FuelSupply
VAR_INPUT
	FuelPressure_AV      : REAL; (* Ist-Druck aus CAN rPfuel *)
	FuelTemperature_AV   : REAL; (* Ist-Kraftstofftemperatur aus MS7 CAN rTfuel [°C] *)
	HW_DI_FuelTank_Empty : BOOL;
END_VAR

VAR_OUTPUT
	HW_DO_EnableAdjPowerSupply  : BOOL;
	HW_AO_FuelPumpSupplyVoltage : DINT; (* Stellgroesse an Klemme %QD3.3 (-10..+10V DAC) *)
END_VAR

VAR_IN_OUT
	fbIO_FuelSupply : FuelSupply;
END_VAR

VAR
	init                    : BOOL := FALSE;
	bRunning                : BOOL := FALSE;
	max_fuelsupply_pressure    : REAL := 10.0; (* bar *)
	max_fuelsupply_temperature : REAL := 100.0; (* °C *)
	voltage_val                : REAL := 0.0;

	Enable                  : INT := 0;
	PID_Controller          : Cont_PIDT1_Par;
	TS                      : REAL := 0.1; (* 100 ms Task-Zykluszeit *)
	T1                      : REAL := 0.0;
	MaxOutput               : REAL := 100.0;
	MinOutput               : REAL := 0.0;
END_VAR

(* 1. Konfiguration & Toleranzen pruefen / zuweisen *)
IF fbIO_FuelSupply.Config.pressure_tolerance > 0.0 THEN
	fbIO_FuelSupply.pressure_tolerance := fbIO_FuelSupply.Config.pressure_tolerance;
ELSE
	fbIO_FuelSupply.pressure_tolerance := 0.5;
END_IF;

IF fbIO_FuelSupply.Config.max_pressure > 0.0 THEN
	max_fuelsupply_pressure := fbIO_FuelSupply.Config.max_pressure;
ELSE
	max_fuelsupply_pressure := 10.0;
END_IF;

IF fbIO_FuelSupply.Config.max_temperature > 0.0 THEN
	max_fuelsupply_temperature := fbIO_FuelSupply.Config.max_temperature;
ELSE
	max_fuelsupply_temperature := 100.0;
END_IF;

fbIO_FuelSupply.tank_empty         := HW_DI_FuelTank_Empty;
fbIO_FuelSupply.AV                 := FuelPressure_AV;
fbIO_FuelSupply.actual_temperature := FuelTemperature_AV;

(* 1b. Prozessueberwachung & Toleranzvergleich (immer aktiv, auch im Standby!) *)
fbIO_FuelSupply.overpressure_error    := (fbIO_FuelSupply.AV > max_fuelsupply_pressure);
fbIO_FuelSupply.overtemperature_error := (fbIO_FuelSupply.actual_temperature > max_fuelsupply_temperature);
fbIO_FuelSupply.SVreached             := (ABS(fbIO_FuelSupply.AV - fbIO_FuelSupply.SV) <= fbIO_FuelSupply.pressure_tolerance);

ACT_SET_PIDvalues;
IF NOT init THEN
	init := TRUE;
END_IF;

(* 2. ENABLE GATE *)
IF NOT fbIO_FuelSupply.enable THEN
	bRunning                    := FALSE;
	HW_DO_EnableAdjPowerSupply  := FALSE;
	HW_AO_FuelPumpSupplyVoltage := 0;
	fbIO_FuelSupply.running     := FALSE;
	Enable                      := 0;
	(* PID-Integrator im Stopp/Standby aktiv auf 0 zuruecksetzen *)
	PID_Controller(
		Enable    := 0,
		SetValue  := 0.0,
		ActValue  := fbIO_FuelSupply.AV,
		PValue    := fbIO_FuelSupply.Config.PID[1],
		IValue    := fbIO_FuelSupply.Config.PID[2],
		DValue    := fbIO_FuelSupply.Config.PID[3],
		TS        := TS,
		T1        := T1,
		MaxOutput := MaxOutput,
		MinOutput := MinOutput
	);
	fbIO_FuelSupply.pid_error := PID_Controller.Error;
	RETURN;
END_IF;

(* 3. Einheitliches, stopp-dominantes Start/Stopp-Handling *)
IF fbIO_FuelSupply.stop THEN
	bRunning              := FALSE;
	fbIO_FuelSupply.start := FALSE;
	fbIO_FuelSupply.stop  := FALSE;
ELSIF fbIO_FuelSupply.start THEN
	bRunning              := TRUE;
	fbIO_FuelSupply.start := FALSE;
END_IF;

HW_DO_EnableAdjPowerSupply := bRunning;
fbIO_FuelSupply.running    := bRunning;

(* PID-Regler nur bei aktivem Start freigeben; bei Stopp aktiv resetten (Anti-Windup) *)
IF bRunning THEN
	Enable := 3;
ELSE
	Enable := 0;
END_IF;

(* 5. Neuen Sollwert übernehmen *)
IF ABS(fbIO_FuelSupply.SV - fbIO_FuelSupply.SVreq) > 0.01 THEN
	IF fbIO_FuelSupply.SVreq < max_fuelsupply_pressure THEN
		fbIO_FuelSupply.SVaccepted := TRUE;
	ELSE
		fbIO_FuelSupply.SVaccepted := FALSE;
	END_IF;
	
	IF fbIO_FuelSupply.SVaccepted THEN
		fbIO_FuelSupply.SV := fbIO_FuelSupply.SVreq;
	END_IF;
END_IF;

(* 6. PID-Regler aufrufen *)
PID_Controller(
	Enable    := Enable,
	SetValue  := fbIO_FuelSupply.SV,
	ActValue  := fbIO_FuelSupply.AV,
	PValue    := fbIO_FuelSupply.Config.PID[1],
	IValue    := fbIO_FuelSupply.Config.PID[2],
	DValue    := fbIO_FuelSupply.Config.PID[3],
	TS        := TS,
	T1        := T1,
	MaxOutput := MaxOutput,
	MinOutput := MinOutput
);

fbIO_FuelSupply.pid_error := PID_Controller.Error;

(* 7. Ausgangsspannung berechnen und auf Klemme %QD3.3 skalieren (-10V..+10V, 65536 Stufen) *)
IF HW_DO_EnableAdjPowerSupply AND MaxOutput > 0.0 THEN
	voltage_val := (PID_Controller.OutVar / MaxOutput) * 10.0; (* 0.0 .. 10.0 V *)
	IF voltage_val < 0.0 THEN
		voltage_val := 0.0;
	ELSIF voltage_val > 10.0 THEN
		voltage_val := 10.0;
	END_IF;

	(* Symmetrisch skalieren: -10V = -32768, 0V = 0, +10V = 32767 *)
	HW_AO_FuelPumpSupplyVoltage := REAL_TO_DINT(
		FUN_ScaleRaw_to_Value(
			RawValue   := voltage_val,
			ScaledLow  := -32768.0,
			ScaledHigh := 32767.0,
			RawLow     := -10.0,
			RawHigh    := 10.0
		)
	);
ELSE
	HW_AO_FuelPumpSupplyVoltage := 0;
END_IF;

(* 8. Sollwert erreicht pruefen *)
IF ABS(fbIO_FuelSupply.AV - fbIO_FuelSupply.SV) < fbIO_FuelSupply.pressure_tolerance THEN
	fbIO_FuelSupply.SVreached := TRUE;
ELSE
	fbIO_FuelSupply.SVreached := FALSE;
END_IF;

END_FUNCTION_BLOCK

ACTIONS
	ACTION ACT_SET_PIDvalues
		IF fbIO_FuelSupply.setPID OR NOT init THEN
			IF fbIO_FuelSupply.Config.PID[1] <> 0.0 OR fbIO_FuelSupply.Config.PID[2] <> 0.0 THEN
				fbIO_FuelSupply.PID[1] := fbIO_FuelSupply.Config.PID[1];
				fbIO_FuelSupply.PID[2] := fbIO_FuelSupply.Config.PID[2];
				fbIO_FuelSupply.PID[3] := fbIO_FuelSupply.Config.PID[3];
			END_IF;
			fbIO_FuelSupply.setPID := FALSE;
		END_IF;
	END_ACTION
END_ACTIONS
