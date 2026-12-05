FUNCTION_BLOCK FB_OilConditioning
VAR_INPUT
	CAN_AI_OilTemperature : REAL;
	ActualOilPressure     : REAL; (* Skalierter Oeldruck aus FB_AnalogSensor *)
END_VAR

VAR_OUTPUT
	HW_AO_OilPressure           : DINT;
	HW_DO_EnableOilFan          : BOOL;
	HW_DO_EnableOilConditioning : BOOL;
END_VAR

VAR_IN_OUT
	fbIO_OilConditioning : OilConditioning;
END_VAR

VAR
	bRunning                : BOOL := FALSE;
	voltage_val             : REAL := 0.0;
	
	Enable                  : INT := 0;
	PID_Controller          : Cont_PIDT1_Par;
	TS                      : REAL := 0.1; (* 100 ms Task-Zykluszeit *)
	T1                      : REAL := 0.0;
	MaxOutput               : REAL := 100.0;
	MinOutput               : REAL := 0.0;
END_VAR

(* 1. Konfiguration & Toleranzen pruefen / zuweisen *)

IF fbIO_OilConditioning.Config.pressure_tolerance > 0.0 THEN
	fbIO_OilConditioning.pressure_tolerance := fbIO_OilConditioning.Config.pressure_tolerance;
ELSE
	fbIO_OilConditioning.pressure_tolerance := 0.5;
END_IF;

IF fbIO_OilConditioning.Config.temperature_tolerance > 0.0 THEN
	fbIO_OilConditioning.temperature_tolerance := fbIO_OilConditioning.Config.temperature_tolerance;
ELSE
	fbIO_OilConditioning.temperature_tolerance := 2.0;
END_IF;

(* 2. Skalierte Messwerte uebernehmen *)
fbIO_OilConditioning.actualOil_pressure    := ActualOilPressure;
fbIO_OilConditioning.actualOil_temperature := CAN_AI_OilTemperature;

(* 2b. Prozessueberwachung & Toleranzvergleich (immer aktiv, auch im Standby!) *)
IF fbIO_OilConditioning.Config.max_oil_pressure > 0.0 THEN
	fbIO_OilConditioning.overpressure_error := (fbIO_OilConditioning.actualOil_pressure > fbIO_OilConditioning.Config.max_oil_pressure);
ELSE
	fbIO_OilConditioning.overpressure_error := (fbIO_OilConditioning.actualOil_pressure > 10.0);
END_IF;

IF fbIO_OilConditioning.Config.max_oil_temperature > 0.0 THEN
	fbIO_OilConditioning.overtemperature_error := (fbIO_OilConditioning.actualOil_temperature > fbIO_OilConditioning.Config.max_oil_temperature);
ELSE
	fbIO_OilConditioning.overtemperature_error := (fbIO_OilConditioning.actualOil_temperature > 95.0);
END_IF;

fbIO_OilConditioning.temperature_SVreached := (ABS(fbIO_OilConditioning.actualOil_temperature - fbIO_OilConditioning.setOil_temperature) <= fbIO_OilConditioning.temperature_tolerance);
fbIO_OilConditioning.pressure_SVreached    := (ABS(fbIO_OilConditioning.actualOil_pressure - fbIO_OilConditioning.setOil_pressure) <= fbIO_OilConditioning.pressure_tolerance);

(* 3. ENABLE GATE *)
IF NOT fbIO_OilConditioning.enable THEN
	bRunning := FALSE;
	Enable   := 0;
	HW_DO_EnableOilConditioning := FALSE;
	HW_DO_EnableOilFan := FALSE;
	HW_AO_OilPressure := 0;
	fbIO_OilConditioning.pressure_SVaccepted := FALSE;
	fbIO_OilConditioning.temperature_SVaccepted := FALSE;
	(* PID-Integrator im Stopp/Standby aktiv auf 0 zuruecksetzen *)
	PID_Controller(
		Enable    := 0,
		SetValue  := 0.0,
		ActValue  := fbIO_OilConditioning.actualOil_pressure,
		PValue    := fbIO_OilConditioning.Config.PID[1],
		IValue    := fbIO_OilConditioning.Config.PID[2],
		DValue    := fbIO_OilConditioning.Config.PID[3],
		TS        := TS,
		T1        := T1,
		MaxOutput := MaxOutput,
		MinOutput := MinOutput
	);
	fbIO_OilConditioning.pid_error := PID_Controller.Error;
	RETURN;
END_IF;

(* 4. Einheitliches, stopp-dominantes Start/Stopp-Handling *)
IF fbIO_OilConditioning.stop THEN
	bRunning                   := FALSE;
	fbIO_OilConditioning.start := FALSE;
	fbIO_OilConditioning.stop  := FALSE;
ELSIF fbIO_OilConditioning.start THEN
	bRunning                   := TRUE;
	fbIO_OilConditioning.start := FALSE;
END_IF;

HW_DO_EnableOilConditioning := bRunning;

(* 5. Luefter ansteuern *)
IF (fbIO_OilConditioning.actualOil_temperature - fbIO_OilConditioning.setOil_temperature) > (3.0 * fbIO_OilConditioning.temperature_tolerance) 
	OR fbIO_OilConditioning.actualOil_temperature > fbIO_OilConditioning.Config.max_oil_temperature THEN
	HW_DO_EnableOilFan := TRUE;
ELSE
	HW_DO_EnableOilFan := FALSE;
END_IF;

(* 6. Sollwert Druck pruefen & PID-Regler zyklisch ausfuehren *)
fbIO_OilConditioning.pressure_SVaccepted := INRANGE(
	Lower := fbIO_OilConditioning.Config.min_oil_pressure,
	Value := fbIO_OilConditioning.setOil_pressure,
	Upper := fbIO_OilConditioning.Config.max_oil_pressure
);

IF bRunning AND fbIO_OilConditioning.pressure_SVaccepted THEN
	Enable := 3;
ELSE
	Enable := 0;
END_IF;

(* PID-Regler zyklisch aufrufen: Enable=3 regelt, Enable=0 resettet Integrator auf 0 *)
PID_Controller(
	Enable    := Enable,
	SetValue  := fbIO_OilConditioning.setOil_pressure,
	ActValue  := fbIO_OilConditioning.actualOil_pressure,
	PValue    := fbIO_OilConditioning.Config.PID[1],
	IValue    := fbIO_OilConditioning.Config.PID[2],
	DValue    := fbIO_OilConditioning.Config.PID[3],
	TS        := TS,
	T1        := T1,
	MaxOutput := MaxOutput,
	MinOutput := MinOutput
);
fbIO_OilConditioning.pid_error := PID_Controller.Error;

IF (Enable = 3) AND (MaxOutput > 0.0) THEN
	(* Ausgangsspannung berechnen und auf Klemme %QD3.2 skalieren (-10V..+10V) *)
	voltage_val := (PID_Controller.OutVar / MaxOutput) * 10.0; (* 0.0 .. 10.0 V *)
	IF voltage_val < 0.0 THEN
		voltage_val := 0.0;
	ELSIF voltage_val > 10.0 THEN
		voltage_val := 10.0;
	END_IF;

	(* Symmetrisch skalieren: -10V = -32768, 0V = 0, +10V = 32767 *)
	HW_AO_OilPressure := REAL_TO_DINT(
		FUN_ScaleRaw_to_Value(
			RawValue   := voltage_val,
			ScaledLow  := -32768.0,
			ScaledHigh := 32767.0,
			RawLow     := -10.0,
			RawHigh    := 10.0
		)
	);
ELSE
	HW_AO_OilPressure := 0;
END_IF;

(* 7. Sollwert Temperatur pruefen *)
fbIO_OilConditioning.temperature_SVaccepted := INRANGE(
	Lower := fbIO_OilConditioning.Config.min_oil_temperature,
	Value := fbIO_OilConditioning.setOil_temperature,
	Upper := fbIO_OilConditioning.Config.max_oil_temperature
);

END_FUNCTION_BLOCK
