PROGRAM MAIN

(*
================================================================================
Projekt   : P26002_Bosch_HDPump_PLC
Programm  : MAIN (100 ms Zyklustask)
Aufgabe   : Uebergeordnete Pruefstands-Ablaufsteuerung, Konditionierung,
            Zustandsautomat, Fehler- und Warnungsaggregation, Task-Synchronisation
================================================================================
*)
VAR
	next_state         : state_system;
	last_state         : state_system;

	(* GLOBAL ERROR HANDLING *)
	was_error          : BOOL := FALSE;
	ErrorDelayTimer    : TON;
	TriggerTime        : TIME := T#1s;
	ResetTrigger       : TP;
	StopTrigger        : TP;

	(* Aggregations-Arrays *)
	ALARM_ARRAY        : ARRAY [1..20] OF BOOL;
	WARNING_ARRAY      : ARRAY [1..50] OF BOOL;
	ERROR_ARRAY        : ARRAY [1..50] OF BOOL;
	i                  : INT;
	w                  : INT;

	(* Temporaere Messdaten / E/A *)
	mass6000_raw_data  : ARRAY [0..19] OF BYTE;
END_VAR

(* 1. Safety und Not-Aus einlesen *)
ACT_EmgStop_bySoftware;
ACT_READ_SafetyStatus;

(* 2. Fehler und Warnungen aggregieren *)
ACT_CheckErrors;
ACT_CheckWarnings;

(* 3. Statusampel zyklisch berechnen *)
fbSignalLights(
	State        := system.state,
	Alarm        := system.alarm OR system.error,
	Warning      := system.warning,
	PeriodTime   := T#1s,
	UserOut      := User.Output
);

(* 4. Pruefstands-Zustandsautomat & Automatik-Manager *)
ACT_StateMachine;

(* 5. Konditionierungs-Geraete aufrufen (Oel, Kraftstoff, Thermostat, Coriolis) *)
ACT_Devices_Conditioning;

(* 6. Entkoppelte Task-Schnittstellen synchronisieren (Drive_IF, CAN_IF) *)
ACT_TaskInterface_Sync;

(* 7. Uebergabe an User.Output (HMI) und RETAIN-Sicherung *)
Act_UserOutput;

END_PROGRAM

ACTIONS

ACTION ACT_InitSystem
	(* RETAIN-Einstellungen laden *)
	User.Settings := Retain_Settings;

	(* Standard-Parameter vorbesetzen falls RETAIN noch nicht initialisiert *)
	IF User.Settings.tLapPulseLen = T#0s THEN
		User.Settings.tLapPulseLen := T#50ms;
		User.Settings.coldStart_RPM := 2000.0;
		User.Settings.coldStart_oil_pressure := 1.8;
		User.Settings.coldStart_oil_min_tempterature := 50.0;
		User.Settings.coldStart_fuelsupply_pressure := 2.0;
		User.Settings.normalOperation_oil_pressure := 2.5;
		User.Settings.normalOperation_fuelsupply_pressure := 6.0;
		User.Settings.SupplyFuelPump_pressure_tolerance := 0.5;
		User.Settings.OilConditioning_pressure_tolerance := 0.5;
		User.Settings.OilConditioning_temperature_tolerance := 2.0;
	END_IF;

	(* Handbedienungs-Sollwerte mit sinnvollen Startwerten vorbesetzen *)
	IF User.Input.Manual_OilPressure = 0.0 THEN
		User.Input.Manual_OilPressure := User.Settings.normalOperation_oil_pressure;
	END_IF;
	IF User.Input.Manual_OilTemp = 0.0 THEN
		User.Input.Manual_OilTemp := User.Settings.coldStart_oil_min_tempterature;
	END_IF;
	IF User.Input.Manual_FuelPressure = 0.0 THEN
		User.Input.Manual_FuelPressure := User.Settings.coldStart_fuelsupply_pressure;
	END_IF;
	IF User.Input.Manual_ThermostatTemp = 0.0 THEN
		User.Input.Manual_ThermostatTemp := 20.0;
	END_IF;
END_ACTION

ACTION ACT_EmgStop_bySoftware
	StopTrigger(IN := User.Input.EmgStop_Req_byUser, PT := TriggerTime);
	req_EmgStop_bySoftware := StopTrigger.Q;

	IF req_EmgStop_bySoftware THEN
		system.ALARM_EmgStop_bySoftware_activated := TRUE;
		User.Input.EmgStop_Req_byUser := FALSE;
	END_IF;
END_ACTION

ACTION ACT_READ_SafetyStatus
	(* 1. Safety-Kanalzuordnung (Sicherheitsmodul SAI205 / Not-Aus-Taster) *)
	ALARM_ARRAY[1]  := system.ALARM_SAI_DiagnosticError;
	ALARM_ARRAY[2]  := system.ALARM_NotAusTaster_1_STFS1;
	ALARM_ARRAY[3]  := system.ALARM_NotAusTaster_2_BPSF1;
	ALARM_ARRAY[4]  := system.ALARM_NotAusTaster_1_STFS1_Discrepancy;
	ALARM_ARRAY[5]  := system.ALARM_NotAusTaster_2_BPSF1_Discrepancy;
	ALARM_ARRAY[6]  := system.ALARM_EmgStop_bySoftware_activated;
	ALARM_ARRAY[7]  := system.ALARM_SafetyDoor_Open;
	ALARM_ARRAY[8]  := system.ALARM_QA1_Discrepancy;
	ALARM_ARRAY[9]  := system.ALARM_QA2_Discrepancy;
	ALARM_ARRAY[10] := system.ALARM_Drive_Fault;

	(* Reserve 11..20 *)
	FOR i := 11 TO 20 DO
		ALARM_ARRAY[i] := FALSE;
	END_FOR;

	(* Sammel-Alarm bilden *)
	system.alarm := FALSE;
	FOR i := 1 TO 20 DO
		IF ALARM_ARRAY[i] THEN
			system.alarm := TRUE;
			EXIT;
		END_IF;
	END_FOR;
END_ACTION

ACTION ACT_CheckErrors
	(* 1. Safety Alarme *)
	ERROR_ARRAY[1]  := system.ALARM_SAI_DiagnosticError;
	ERROR_ARRAY[2]  := system.ALARM_NotAusTaster_1_STFS1;
	ERROR_ARRAY[3]  := system.ALARM_NotAusTaster_2_BPSF1;
	ERROR_ARRAY[4]  := system.ALARM_NotAusTaster_1_STFS1_Discrepancy;
	ERROR_ARRAY[5]  := system.ALARM_NotAusTaster_2_BPSF1_Discrepancy;
	ERROR_ARRAY[6]  := system.ALARM_EmgStop_bySoftware_activated;
	ERROR_ARRAY[7]  := system.ALARM_SafetyDoor_Open;
	ERROR_ARRAY[8]  := system.ALARM_QA1_Discrepancy;
	ERROR_ARRAY[9]  := system.ALARM_QA2_Discrepancy;

	(* 2. Antrieb SEW MOVIAXIS (aus 1-ms-Task) *)
	ERROR_ARRAY[10] := Drive_IF.Status.bDriveError;

	(* 3. CAN-Kommunikation / Broker (aus 10-ms-Task) *)
	ERROR_ARRAY[11] := CAN_IF.bBrokerError;

	(* 4. Prozessueberwachung Kraftstoff *)
	ERROR_ARRAY[12] := HW_DI_FuelTank_Empty;
	ERROR_ARRAY[13] := (FuelSupply.AV > 10.0); (* Ueberdruck Kraftstoff *)

	(* 5. Prozessueberwachung Oelkonditionierung *)
	ERROR_ARRAY[14] := (OilConditioning.actualOil_pressure > 10.0);   (* Ueberdruck Oel *)
	ERROR_ARRAY[15] := (OilConditioning.actualOil_temperature > 95.0); (* Uebertemperatur Oel *)

	(* 6. Thermostat & Coriolis Durchflussmesser *)
	ERROR_ARRAY[16] := Thermostat.device_alarm OR Thermostat.watchdog_error;
	ERROR_ARRAY[17] := fbMASS6000.bEnable AND NOT fbMASS6000.bAllValid;

	(* Reserve 18..50 *)
	FOR i := 18 TO 50 DO
		ERROR_ARRAY[i] := FALSE;
	END_FOR;

	(* Zentrales Fehler-Flag bilden *)
	system.error := FALSE;
	FOR i := 1 TO 50 DO
		IF ERROR_ARRAY[i] THEN
			system.error := TRUE;
			EXIT;
		END_IF;
	END_FOR;
END_ACTION

ACTION ACT_CheckWarnings
	(* 1. Automatik-Manager Warnzustand *)
	WARNING_ARRAY[1] := (AutomaticOperation.State = OP_ERROR_SHUTDOWN) OR (AutomaticOperation.State = OP_ERROR);

	(* 2. Bosch MS7 ECU Status *)
	WARNING_ARRAY[2] := NOT HW_DI_ECU_RUNNING;

	(* 3. Antriebsbereitschaft (1 ms Task) *)
	WARNING_ARRAY[3] := NOT Drive_IF.Status.bDriveReady;

	(* 4. Konditionierung Toleranzabweichungen *)
	WARNING_ARRAY[4] := NOT OilConditioning.temperature_SVreached;
	WARNING_ARRAY[5] := NOT OilConditioning.pressure_SVreached;
	WARNING_ARRAY[6] := NOT FuelSupply.SVreached;
	WARNING_ARRAY[7] := NOT Thermostat.SVreached;

	(* 5. Massendurchflussmessung *)
	WARNING_ARRAY[8] := fbMASS6000.bEnable AND NOT fbMASS6000.bMassflowValid;

	(* 6. CAN Kommunikation *)
	WARNING_ARRAY[9] := CAN_IF.bBrokerError;

	(* Reserve 10..50 *)
	FOR i := 10 TO 50 DO
		WARNING_ARRAY[i] := FALSE;
	END_FOR;

	(* Zentrales Warnungs-Flag bilden *)
	system.warning := FALSE;
	FOR i := 1 TO 50 DO
		IF WARNING_ARRAY[i] THEN
			system.warning := TRUE;
			EXIT;
		END_IF;
	END_FOR;
END_ACTION

ACTION ACT_StateMachine
	(* Defaults *)
	AutomaticOperation.Enable := FALSE;
	AutomaticOperation.Reset  := FALSE;

	system.state := next_state;

	CASE system.state OF
		SYS_STANDBY:
			IF system.alarm OR system.error THEN
				next_state := SYS_ERROR;
				RETURN;
			END_IF;

			IF NOT system.is_init THEN
				ACT_InitSystem;
				system.is_init := TRUE;
			END_IF;

			(* Alle Aggregate im Standby sicher abschalten *)
			OilConditioning.enable := FALSE;
			OilConditioning.start  := FALSE;
			OilConditioning.stop   := TRUE;
			FuelSupply.enable      := FALSE;
			FuelSupply.start       := FALSE;
			FuelSupply.stop        := TRUE;
			Thermostat.enable      := FALSE;
			Thermostat.start       := FALSE;
			Thermostat.stop        := TRUE;

			IF User.Input.OperationModeReq THEN
				next_state := SYS_AUTO_READY;
			END_IF;

			IF User.Input.ManualModeReq THEN
				next_state := SYS_MANUAL;
			END_IF;

		SYS_ERROR:
			ResetTrigger(IN := User.Input.reset_Error_byUser, PT := TriggerTime);

			(* Im Fehlerfall alle Aggregate sofort abschalten *)
			OilConditioning.enable := FALSE;
			OilConditioning.start  := FALSE;
			OilConditioning.stop   := TRUE;
			FuelSupply.enable      := FALSE;
			FuelSupply.start       := FALSE;
			FuelSupply.stop        := TRUE;
			Thermostat.enable      := FALSE;
			Thermostat.start       := FALSE;
			Thermostat.stop        := TRUE;

			IF ResetTrigger.Q THEN
				reset_EmgStop := TRUE;
				system.ALARM_EmgStop_bySoftware_activated := FALSE;
				User.Input.reset_Error_byUser := FALSE;
				AutomaticOperation.Enable := TRUE;
				next_state := SYS_STANDBY;
			END_IF;

		SYS_AUTO_BUSY, SYS_AUTO_READY:
			IF system.alarm OR system.error THEN
				next_state := SYS_ERROR;
				RETURN;
			END_IF;

			IF HW_DI_ECU_RUNNING THEN
				AutomaticOperation.Enable := TRUE;
			ELSE
				AutomaticOperation.Enable := FALSE;
			END_IF;

			IF User.Input.reset_Error_byUser THEN
				AutomaticOperation.Reset := TRUE;
			END_IF;

			IF User.Input.StandbyModeReq THEN
				AutomaticOperation.Stop := TRUE;
			END_IF;

		SYS_MANUAL:
			IF system.alarm OR system.error THEN
				next_state := SYS_ERROR;
				RETURN;
			END_IF;

			IF User.Input.StandbyModeReq THEN
				next_state := SYS_STANDBY;
				RETURN;
			END_IF;

			(* --- Handbetrieb: Oelkonditionierung --- *)
			OilConditioning.enable := TRUE;
			OilConditioning.start  := User.Input.Manual_OilStart;
			OilConditioning.stop   := NOT User.Input.Manual_OilStart;
			OilConditioning.setOil_pressure    := User.Input.Manual_OilPressure;
			OilConditioning.setOil_temperature := User.Input.Manual_OilTemp;

			(* --- Handbetrieb: Kraftstoffversorgung --- *)
			FuelSupply.enable := TRUE;
			IF User.Input.Manual_FuelStart THEN
				IF NOT FuelSupply.running THEN
					FuelSupply.start := TRUE;
					FuelSupply.stop  := FALSE;
				END_IF;
			ELSE
				IF FuelSupply.running THEN
					FuelSupply.stop  := TRUE;
					FuelSupply.start := FALSE;
				END_IF;
			END_IF;
			FuelSupply.SVreq := User.Input.Manual_FuelPressure;

			(* --- Handbetrieb: Thermostat --- *)
			Thermostat.enable := TRUE;
			IF User.Input.Manual_ThermostatStart THEN
				Thermostat.start := TRUE;
				Thermostat.stop  := FALSE;
			ELSE
				Thermostat.start := FALSE;
				Thermostat.stop  := TRUE;
			END_IF;
			Thermostat.target_setpoint := User.Input.Manual_ThermostatTemp;
	ELSE
		next_state := SYS_ERROR;
		system.status_msg := 'ERROR: State Request NOT allowed!';
	END_CASE;

	(* Automatik-Ablaufbaustein aufrufen *)
	AutomaticOperation(
		system_state       := system,
		IO_User            := User,
		IO_Thermostat      := Thermostat,
		IO_OilConditioning := OilConditioning,
		IO_FuelSupply      := FuelSupply,
		IO_GlobalOP_List   := OP_List
	);

	(* Rueckfuehrung aus Automatik-Zustand *)
	CASE AutomaticOperation.State OF
		OP_PREP, OP_EXECUTE:
			next_state := SYS_AUTO_BUSY;

		OP_FINISHED:
			next_state := SYS_STANDBY;
	END_CASE;

	(* Flanken-Flags im UserInput zuruecksetzen *)
	User.Input.reset_Error_byUser := FALSE;
	User.Input.StandbyModeReq      := FALSE;
	User.Input.OperationModeReq    := FALSE;
	User.Input.ManualModeReq       := FALSE;

	last_state := system.state;
END_ACTION

ACTION ACT_Devices_Conditioning
	(* 1. Thermostat (Huber RS232) *)
	fbThermostat(
		fbIO_Thermostat := Thermostat,
		SupplyFuelPump_temperature_tolerance := User.Settings.SupplyFuelPump_temperature_tolerance
	);

	(* 2. Oelkonditionierung *)
	fbOilConditioning(
		fbIO_OilConditioning                 := OilConditioning,
		OilConditioning_pressure_tolerance    := User.Settings.OilConditioning_pressure_tolerance,
		OilConditioning_temperature_tolerance := User.Settings.OilConditioning_temperature_tolerance
	);

	(* 3. Kraftstoffversorgung (Niederdruckpumpe) *)
	fbFuelSupply(
		fbIO_FuelSupply                   := FuelSupply,
		HW_DI_FuelTank_Empty              := HW_DI_FuelTank_Empty,
		SupplyFuelPumpPIDsettings         := User.Settings.SupplyFuelPumpPIDsettings,
		SupplyFuelPump_pressure_tolerance := User.Settings.SupplyFuelPump_pressure_tolerance
	);

	(* 4. Coriolis Massendurchflussmesser (Siemens SITRANS FC MASS 6000) *)
	fbMASS6000(
		bEnable := TRUE,
		Data    := mass6000_raw_data
	);
END_ACTION

ACTION ACT_TaskInterface_Sync
	(* ========================================================================= *)
	(* A. Synchronisation mit PRG_RPM_Control_1ms (1-ms-Echtzeittask)            *)
	(* ========================================================================= *)
	(* Kommandos an 1-ms-Antrieb bereitstellen *)
	Drive_IF.Cmd.bEnable           := (system.state = SYS_AUTO_BUSY) OR (system.state = SYS_MANUAL);
	Drive_IF.Cmd.bStartSequence    := AutomaticOperation.start_sequence;
	Drive_IF.Cmd.bStopSequence     := AutomaticOperation.stop_sequence;
	Drive_IF.Cmd.fColdStartRpm     := AutomaticOperation.coldStart_RPM;
	Drive_IF.Cmd.eProfileType      := AutomaticOperation.current_OP.ProfileType;
	Drive_IF.Cmd.stProfileConfig   := AutomaticOperation.current_OP.ProfileConfig;
	Drive_IF.Cmd.bResetDrive       := User.Input.reset_Error_byUser;

	(* Handbetrieb: Drehzahl und Drehrichtung an 1-ms-Antrieb uebergeben *)
	IF (system.state = SYS_MANUAL) AND User.Input.Manual_DriveStart THEN
		Drive_IF.Cmd.fTargetRpmManual  := User.Input.Manual_TargetRPM;
		Drive_IF.Cmd.bDirectionReverse := User.Input.Manual_DriveReverse;
	ELSE
		Drive_IF.Cmd.fTargetRpmManual  := 0.0;
		Drive_IF.Cmd.bDirectionReverse := FALSE;
	END_IF;

	(* Rueckmeldungen aus 1-ms-Antrieb in 100-ms-Strukturen spiegeln *)
	AutomaticOperation.sequence_active := Drive_IF.Status.bSequenceActive;
	User.Output.nActualLaps            := Drive_IF.Status.nCompletedLaps;
	User.Output.tActualTime            := Drive_IF.Status.tElapsedTime;

	(* ========================================================================= *)
	(* B. Synchronisation mit PRG_MS7_CAN_Handler (10-ms-Kommunikationstask)     *)
	(* ========================================================================= *)
	(* Prozesswerte aus 100-ms-Geraeten in CAN_IF.Tx uebertragen *)
	CAN_IF.Tx.rOil_pressure               := OilConditioning.actualOil_pressure;
	CAN_IF.Tx.rOil_temperature            := OilConditioning.actualOil_temperature;
	CAN_IF.Tx.bOil_pressure_OK            := OilConditioning.pressure_SVreached;
	CAN_IF.Tx.bOil_temperature_OK         := OilConditioning.temperature_SVreached;

	CAN_IF.Tx.rFuel_supply_pressure       := FuelSupply.AV;
	CAN_IF.Tx.rFuel_temperature           := fbMASS6000.rTemperature_degC;
	CAN_IF.Tx.bFuel_supply_press_OK       := FuelSupply.SVreached;
	CAN_IF.Tx.bFuel_temperature_OK        := Thermostat.SVreached;

	CAN_IF.Tx.rFuel_Mass_Flow_1           := fbMASS6000.rMassflow_kgh;
	CAN_IF.Tx.bValid_Fuel_Mass_Flow       := fbMASS6000.bMassflowValid;

	(* Stoerungsmaske bilden fuer CAN ID 16#800 *)
	CAN_IF.Tx.wERROR_Bits.0               := system.error;
	CAN_IF.Tx.wERROR_Bits.1               := system.alarm;
	CAN_IF.Tx.wERROR_Bits.2               := Drive_IF.Status.bDriveError;
	CAN_IF.Tx.wERROR_Bits.3               := HW_DI_FuelTank_Empty;
END_ACTION

ACTION Act_UserOutput
	(* RETAIN-Sicherung *)
	Retain_Settings := User.Settings;

	(* Systemzustand an User.Output spiegeln *)
	User.Output.SystemState := system;
END_ACTION

END_ACTIONS
