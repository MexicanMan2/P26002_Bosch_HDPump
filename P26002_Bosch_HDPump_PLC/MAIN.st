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
	rMassflowMax       : REAL := 0.0;
	rMassflowDiffPct   : REAL := 0.0;
END_VAR

(* 0. Systeminitialisierung beim ersten Start *)
IF NOT system.is_init THEN
	ACT_InitSystem;
	system.is_init := TRUE;
END_IF;

(* 1. Safety und Not-Aus einlesen (Eingabe) *)
ACT_EmgStop_bySoftware;
ACT_READ_SafetyStatus;

(* 2. Analogsensoren & Coriolis einlesen und skalieren (Eingabe) *)
ACT_Devices_Sensors;

(* 3. User.Settings zyklisch an Geraete-Konfigurationen spiegeln *)
ACT_SyncSettings;

(* 4. Fehler und Warnungen aggregieren (vor StateMachine fuer sofortige Reaktion) *)
ACT_CheckErrors;
ACT_CheckWarnings;

(* 5. Pruefstands-Zustandsautomat & Automatik-Manager (Verarbeitung) *)
ACT_StateMachine;

(* 6. Konditionierungs-Geraete ansteuern (Ausgabe im selben Zyklus) *)
ACT_Devices_Conditioning;

(* 7. Statusampel zyklisch berechnen *)
fbSignalLights(
	State        := system.state,
	Alarm        := system.alarm OR system.error,
	Warning      := system.warning,
	PeriodTime   := T#1s,
	UserOut      := User.Output
);

(* 8. Entkoppelte Task-Schnittstellen synchronisieren (Drive_IF, CAN_IF) *)
ACT_TaskInterface_Sync;

(* 9. Uebergabe an User.Output (HMI) und RETAIN-Sicherung *)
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

	IF User.Settings.MASS6000_max_deviation_percent <= 0.0 THEN
		User.Settings.MASS6000_max_deviation_percent := 5.0;
	END_IF;
	IF User.Settings.MASS6000_min_flow_for_check <= 0.0 THEN
		User.Settings.MASS6000_min_flow_for_check := 0.5;
	END_IF;
	IF User.Settings.Thermostat_fan_on_offset <= 0.0 THEN
		User.Settings.Thermostat_fan_on_offset  := 3.0;
		User.Settings.Thermostat_fan_off_offset := 1.0;
	END_IF;

	(* Geraete-Konfigurationen mit Standard-Defaults vorbesetzen *)
	IF OilConditioning.Config.max_oil_pressure = 0.0 THEN
		OilConditioning.Config.name := 'Oelkonditionierung';
		OilConditioning.Config.pressure_tolerance := 0.5;
		OilConditioning.Config.temperature_tolerance := 2.0;
		OilConditioning.Config.max_oil_pressure := 10.0;
		OilConditioning.Config.max_oil_temperature := 90.0;
		OilConditioning.Config.PID[1] := 1.0;
		OilConditioning.Config.PID[2] := 0.1;
		OilConditioning.Config.PID[3] := 0.0;
	END_IF;

	IF FuelSupply.Config.max_pressure = 0.0 THEN
		FuelSupply.Config.name := 'Kraftstoffversorgung';
		FuelSupply.Config.pressure_tolerance := 0.5;
		FuelSupply.Config.max_pressure := 10.0;
		FuelSupply.Config.PID[1] := 1.0;
		FuelSupply.Config.PID[2] := 0.1;
		FuelSupply.Config.PID[3] := 0.0;
	END_IF;

	IF Thermostat.Config.SV_tolerance = 0.0 THEN
		Thermostat.Config.name := 'Thermostat';
		Thermostat.Config.SV_tolerance := 0.5;
		Thermostat.Config.max_value := 90;
		Thermostat.Config.min_value := 20;
	END_IF;

	IF FuelTank.Config.max_limit_value = 0.0 THEN
		FuelTank.Config.name := 'Kraftstofftank';
		FuelTank.Config.min_limit_value := 0.0;
		FuelTank.Config.max_limit_value := 100.0;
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

ACTION ACT_SyncSettings
	(* Aenderungen in User.Settings zyklisch an die Geraete-Configs uebernehmen *)
	IF User.Settings.OilConditioning_pressure_tolerance > 0.0 THEN
		OilConditioning.Config.pressure_tolerance := User.Settings.OilConditioning_pressure_tolerance;
	END_IF;
	IF User.Settings.OilConditioning_temperature_tolerance > 0.0 THEN
		OilConditioning.Config.temperature_tolerance := User.Settings.OilConditioning_temperature_tolerance;
	END_IF;
	IF User.Settings.SupplyFuelPump_pressure_tolerance > 0.0 THEN
		FuelSupply.Config.pressure_tolerance := User.Settings.SupplyFuelPump_pressure_tolerance;
	END_IF;
	IF User.Settings.SupplyFuelPump_temperature_tolerance > 0.0 THEN
		Thermostat.Config.SV_tolerance := User.Settings.SupplyFuelPump_temperature_tolerance;
	END_IF;
	Thermostat.Config.fan_on_offset  := User.Settings.Thermostat_fan_on_offset;
	Thermostat.Config.fan_off_offset := User.Settings.Thermostat_fan_off_offset;
	IF (User.Settings.SupplyFuelPumpPIDsettings[1] <> 0.0) OR (User.Settings.SupplyFuelPumpPIDsettings[2] <> 0.0) THEN
		FuelSupply.Config.PID := User.Settings.SupplyFuelPumpPIDsettings;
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
	(* 1. Safety-PLC Status ueberwachen (NOT SLC_SAFE = Alarm) *)
	system.ALARM_SLC_NotSafe := NOT SLC_SAFE;

	(* 2. Alle Safety-Alarme 1:1 aus system in ALARM_ARRAY abbilden *)
	ALARM_ARRAY[1]  := system.ALARM_NotAusTaster_1_STFS1;
	ALARM_ARRAY[2]  := system.ALARM_EmgStop_bySoftware_activated;
	ALARM_ARRAY[3]  := system.ALARM_SLC_NotSafe;
	ALARM_ARRAY[4]  := system.ALARM_HC_TESTING;
	ALARM_ARRAY[5]  := system.ALARM_HC_SUPPLY;
	ALARM_ARRAY[6]  := system.ALARM_DOOR_TESTING;
	ALARM_ARRAY[7]  := system.ALARM_DOOR_DRIVE;
	ALARM_ARRAY[8]  := system.ALARM_DOOR_KW;
	ALARM_ARRAY[9]  := system.ALARM_EXHAUST_TESTING;
	ALARM_ARRAY[10] := system.ALARM_EXHAUST_SUPPLY;
	ALARM_ARRAY[11] := system.ALARM_LEAKAGE_TESTING;
	ALARM_ARRAY[12] := system.ALARM_LEAKAGE_SUPPLY;
	ALARM_ARRAY[13] := system.ALARM_QA1_Discrepancy;
	ALARM_ARRAY[14] := system.ALARM_QA2_Discrepancy;
	ALARM_ARRAY[15] := system.ALARM_NotAusTaster_1_STFS1_Discrepancy;

	(* Reserve 16..20 *)
	FOR i := 16 TO 20 DO
		ALARM_ARRAY[i] := FALSE;
	END_FOR;

	(* Zentrales Sammel-Alarm-Flag bilden *)
	system.alarm := FALSE;
	FOR i := 1 TO 20 DO
		IF ALARM_ARRAY[i] THEN
			system.alarm := TRUE;
			EXIT;
		END_IF;
	END_FOR;
END_ACTION

ACTION ACT_CheckErrors
	(* 1. Alle Prozess-, Geraete- & Sensorfehler zentral in system einsammeln *)
	system.ERROR_Drive_Fault                  := Drive_IF.Status.bDriveError;
	system.ERROR_CAN_Broker_Error             := CAN_IF.bBrokerError;
	system.ERROR_ECU_ERROR                    := (%ID3.1 > 10000);
	system.ERROR_FuelTank_Empty               := fbFuelTank.TankEmptyAlarm;
	system.ERROR_Fuel_Overpressure            := FuelSupply.overpressure_error;
	system.ERROR_Oil_Overpressure             := OilConditioning.overpressure_error;
	system.ERROR_Oil_Overtemperature          := OilConditioning.overtemperature_error;
	system.ERROR_Sensor_OilPressure_WireBreak := Sensor_OilPressure.wire_break;
	system.ERROR_Sensor_FuelTank_WireBreak    := Sensor_FuelTankLevel.wire_break;
	system.ERROR_AutomaticOperation           := (AutomaticOperation.State = OP_ERROR_SHUTDOWN) OR (AutomaticOperation.State = OP_ERROR);

	(* 2. Alle Errors 1:1 aus system in ERROR_ARRAY abbilden *)
	ERROR_ARRAY[1]  := system.ERROR_Drive_Fault;
	ERROR_ARRAY[2]  := system.ERROR_CAN_Broker_Error;
	ERROR_ARRAY[3]  := system.ERROR_ECU_ERROR;
	ERROR_ARRAY[4]  := system.ERROR_FuelTank_Empty;
	ERROR_ARRAY[5]  := system.ERROR_Fuel_Overpressure;
	ERROR_ARRAY[6]  := system.ERROR_Oil_Overpressure;
	ERROR_ARRAY[7]  := system.ERROR_Oil_Overtemperature;
	ERROR_ARRAY[8]  := system.ERROR_Sensor_OilPressure_WireBreak;
	ERROR_ARRAY[9]  := system.ERROR_Sensor_FuelTank_WireBreak;
	ERROR_ARRAY[10] := system.ERROR_AutomaticOperation;

	(* Reserve 11..50 *)
	FOR i := 11 TO 50 DO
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
	(* 1. Alle Warnungen zentral in system einsammeln *)
	system.WARNING_Drive_NotReady           := NOT Drive_IF.Status.bDriveReady;
	system.WARNING_Fuel_PressureDeviation   := NOT FuelSupply.SVreached;
	system.WARNING_Oil_PressureDeviation    := NOT OilConditioning.pressure_SVreached;
	system.WARNING_Oil_TemperatureDeviation := NOT OilConditioning.temperature_SVreached;
	system.WARNING_Thermostat_Deviation     := NOT Thermostat.SVreached;
	system.WARNING_MASS6000_Invalid         := (fbMASS6001.bEnable AND NOT fbMASS6001.bMassflowValid)
	                                           OR (fbMASS6002.bEnable AND NOT fbMASS6002.bMassflowValid);

	(* Prozentuale Abweichung zwischen MASS6001 und MASS6002 pruefen *)
	rMassflowMax := MAX(ABS(fbMASS6001.rMassflow_kgh), ABS(fbMASS6002.rMassflow_kgh));
	IF fbMASS6001.bMassflowValid AND fbMASS6002.bMassflowValid
	   AND (rMassflowMax >= User.Settings.MASS6000_min_flow_for_check) THEN
		rMassflowDiffPct := (ABS(fbMASS6001.rMassflow_kgh - fbMASS6002.rMassflow_kgh) / rMassflowMax) * 100.0;
		system.WARNING_MASS6000_Deviation := (rMassflowDiffPct > User.Settings.MASS6000_max_deviation_percent);
	ELSE
		rMassflowDiffPct := 0.0;
		system.WARNING_MASS6000_Deviation := FALSE;
	END_IF;

	system.WARNING_FuelTank_Low  := fbFuelTank.TankLowWarning;
	system.WARNING_FuelTank_Full := fbFuelTank.TankFullWarning;

	(* 2. Alle Warnungen 1:1 aus system in WARNING_ARRAY abbilden *)
	WARNING_ARRAY[1] := system.WARNING_Drive_NotReady;
	WARNING_ARRAY[2] := system.WARNING_Fuel_PressureDeviation;
	WARNING_ARRAY[3] := system.WARNING_Oil_PressureDeviation;
	WARNING_ARRAY[4] := system.WARNING_Oil_TemperatureDeviation;
	WARNING_ARRAY[5] := system.WARNING_Thermostat_Deviation;
	WARNING_ARRAY[6] := system.WARNING_MASS6000_Invalid;
	WARNING_ARRAY[7] := system.WARNING_MASS6000_Deviation;
	WARNING_ARRAY[8] := system.WARNING_FuelTank_Low;
	WARNING_ARRAY[9] := system.WARNING_FuelTank_Full;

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
	reset_EmgStop             := FALSE;

	system.state := next_state;

	CASE system.state OF
		SYS_STANDBY:
			(* Nur Safety-ALARM erzwingt sofortigen Wechsel in SYS_ERROR; ERROR leuchtet im Standby nur *)
			IF system.alarm THEN
				next_state := SYS_ERROR;
				RETURN;
			END_IF;

			IF NOT system.is_init THEN
				ACT_InitSystem;
				system.is_init := TRUE;
			END_IF;

			(* Alle Aggregate im Standby sicher abschalten & Basis-/Abschaltwerte setzen *)
			OilConditioning.enable             := FALSE;
			OilConditioning.start              := FALSE;
			OilConditioning.stop               := TRUE;
			OilConditioning.setOil_pressure    := 0.0;
			FuelSupply.enable                  := FALSE;
			FuelSupply.start                   := FALSE;
			FuelSupply.stop                    := TRUE;
			FuelSupply.SV                      := 0.0;
			FuelSupply.SVreq                   := 0.0;
			Thermostat.enable                  := FALSE;
			Thermostat.start                   := FALSE;
			Thermostat.stop                    := TRUE;

			(* Automatikstart nur zulassen, wenn kein ERROR ansteht *)
			IF User.Input.OperationModeReq AND NOT system.error THEN
				next_state := SYS_AUTO_READY;
			END_IF;

			(* Manuellbetrieb (Admin) auch bei anstehendem ERROR zulaessig *)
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
				IF NOT system.alarm THEN
					next_state := SYS_STANDBY;
				END_IF;
			END_IF;

		SYS_AUTO_BUSY, SYS_AUTO_READY:
			(* Im Automatikbetrieb stoppen sowohl ALARM als auch ERROR die Anlage *)
			IF system.alarm OR system.error THEN
				next_state := SYS_ERROR;
				RETURN;
			END_IF;

			AutomaticOperation.Enable := TRUE;

			IF User.Input.reset_Error_byUser THEN
				AutomaticOperation.Reset := TRUE;
			END_IF;

			IF User.Input.StandbyModeReq THEN
				AutomaticOperation.Stop := TRUE;
			END_IF;

		SYS_MANUAL:
			(* Im Manuellbetrieb (Admin) stoppt nur ein Safety-ALARM; ERROR leuchtet nur *)
			IF system.alarm THEN
				next_state := SYS_ERROR;
				RETURN;
			END_IF;

			IF User.Input.StandbyModeReq THEN
				next_state := SYS_STANDBY;
				RETURN;
			END_IF;

			(* --- Handbetrieb: Oelkonditionierung --- *)
			OilConditioning.enable             := TRUE;
			OilConditioning.start              := User.Input.Manual_OilStart;
			OilConditioning.stop               := NOT User.Input.Manual_OilStart;
			OilConditioning.setOil_pressure    := User.Input.Manual_OilPressure;
			OilConditioning.setOil_temperature := User.Input.Manual_OilTemp;

			(* --- Handbetrieb: Kraftstoffversorgung --- *)
			FuelSupply.enable := TRUE;
			FuelSupply.start  := User.Input.Manual_FuelStart;
			FuelSupply.stop   := NOT User.Input.Manual_FuelStart;
			FuelSupply.SVreq  := User.Input.Manual_FuelPressure;

			(* --- Handbetrieb: Thermostat --- *)
			Thermostat.enable          := TRUE;
			Thermostat.start           := User.Input.Manual_ThermostatStart;
			Thermostat.stop            := NOT User.Input.Manual_ThermostatStart;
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
		IO_GlobalOP_List   := OP_List,	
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

ACTION ACT_Devices_Sensors
	(* 1. Oeldruck-Sensor (GIO212 Klemme 3 Kanal 4) *)
	fb_OilPressure(
		Device      := Sensor_OilPressure,
		RawInput    := %ID3.4,
		DefaultName := 'Oeldruck',
		DefaultUnit := 'bar',
		ScaledMin   := 0.0,
		ScaledMax   := 10.0,
		RawMin      := 0.0,
		RawMax      := 65535.0,
		AlarmHigh   := 9.5,
		AlarmLow    := 0.0
	);

	(* 2. Waage / Fuellstand Kraftstofftank (GIO212 Klemme 3 Kanal 9) *)
	fb_FuelTankLevel(
		Device      := Sensor_FuelTankLevel,
		RawInput    := %ID3.9,
		DefaultName := 'Tankfuellstand',
		DefaultUnit := '%',
		ScaledMin   := 0.0,
		ScaledMax   := 100.0,
		RawMin      := 0.0,
		RawMax      := 65535.0,
		AlarmHigh   := 80.0,
		AlarmLow    := 20.0
	);
	
	(* 3. Coriolis Massendurchflussmesser (Siemens SITRANS FC MASS 6000) *)
	fbMASS6001(
		bEnable := TRUE,
		Data    := PN_1_3_Input_byte
	);

	fbMASS6002(
		bEnable := TRUE,
		Data    := PN_1_5_Input_byte
	);
END_ACTION

ACTION ACT_Devices_Conditioning
	(* 1. Thermostat (Huber) + externer Kuehlluefter (%QX4.5) *)
	fbThermostat(
		fbIO_Thermostat   := Thermostat,
		ActualTemperature := fbMASS6001.rTemperature_degC,
		HW_AO_Setpoint    => %QD3.10,
		HW_DO_EnableFan   => %QX4.5
	);

	(* 2. Oelkonditionierung *)
	fbOilConditioning(
		fbIO_OilConditioning        := OilConditioning,
		CAN_AI_OilTemperature       := rToil,
		ActualOilPressure           := Sensor_OilPressure.value,
		HW_AO_OilPressure           => %QD3.2,
		HW_DO_EnableOilFan          => %QX4.2,
		HW_DO_EnableOilConditioning => %QX4.4
	);

	(* 3. Kraftstofftank (skaliertes Gewicht aus Waagen-Sensor) *)
	fbFuelTank(
		fbIO_FuelTank := FuelTank,
		Enable        := TRUE,
		Level        := Sensor_FuelTankLevel.value
	);

	(* 4. Kraftstoffversorgung (Niederdruckpumpe) *)
	fbFuelSupply(
		fbIO_FuelSupply             := FuelSupply,
		FuelPressure_AV             := rPfuel,
		HW_DI_FuelTank_Empty        := FuelTank.tank_empty_alarm,
		HW_AO_FuelPumpSupplyVoltage => %QD3.3,
		HW_DO_EnableAdjPowerSupply => %QX4.3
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
	CAN_IF.Tx.rFuel_temperature           := fbMASS6001.rTemperature_degC;
	CAN_IF.Tx.bFuel_supply_press_OK       := FuelSupply.SVreached;
	CAN_IF.Tx.bFuel_temperature_OK        := Thermostat.SVreached;

	CAN_IF.Tx.rFuel_Mass_Flow_1           := fbMASS6001.rMassflow_kgh;
	CAN_IF.Tx.bValid_Fuel_Mass_Flow       := fbMASS6001.bMassflowValid;

	(* Stoerungsmaske bilden fuer CAN ID 16#800 *)
	CAN_IF.Tx.wERROR_Bits.0               := system.error;
	CAN_IF.Tx.wERROR_Bits.1               := system.alarm;
	CAN_IF.Tx.wERROR_Bits.2               := Drive_IF.Status.bDriveError;
	CAN_IF.Tx.wERROR_Bits.3               := FuelTank.tank_empty_alarm;
END_ACTION

ACTION Act_UserOutput
	(* RETAIN-Sicherung *)
	Retain_Settings := User.Settings;

	(* Systemzustand an User.Output spiegeln *)
	User.Output.SystemState := system;

	(* Automatik-Ausgaenge an User.Output spiegeln *)
	User.Output.op_state := AutomaticOperation.State;
	User.Output.op_busy  := AutomaticOperation.Busy;
	User.Output.op_done  := AutomaticOperation.Done;
	User.Output.op_error := AutomaticOperation.Error;

	IF AutomaticOperation.Error AND (AutomaticOperation.ErrMsg <> '') THEN
		User.Output.operation_status_msg := AutomaticOperation.ErrMsg;
	END_IF;

	(* Geraetestrukturen & Messwerte an User.Output spiegeln (Read-Only Snapshot) *)
	User.Output.OilConditioning := OilConditioning;
	User.Output.FuelSupply      := FuelSupply;
	User.Output.Thermostat      := Thermostat;
	User.Output.FuelTank        := FuelTank;
	User.Output.DriveStatus     := Drive_IF.Status;

	User.Output.MASS6001           := fbMASS6001.stOutput;
	User.Output.MASS6002           := fbMASS6002.stOutput;
	User.Output.rMASS6000_Diff_pct := rMassflowDiffPct;
END_ACTION

END_ACTIONS
