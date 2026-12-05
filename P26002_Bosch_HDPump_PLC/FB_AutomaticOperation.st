FUNCTION_BLOCK FB_AutomaticOperation
VAR_INPUT
	system_state : System;
	Enable  : BOOL;
    Stop    : BOOL;
    Reset   : BOOL;
    sequence_active : BOOL;
    
    coldStart_oil_pressure: REAL := 1.8; (* bar *)
	coldStart_oil_min_tempterature: REAL := 50.0; (* °C *)
	coldStart_fuelsupply_pressure: REAL := 2.0; (* bar *)
	coldStart_fuelsupply_min_tempterature: REAL := 60.0; (* °C *)
	coldStart_RPM_settings: REAL := 2000.0; 
	
	normalOperation_oil_pressure: REAL := 2.5; (* bar *)
	normalOperation_fuelsupply_pressure: REAL := 6.0; (* bar *)
END_VAR

VAR_OUTPUT
	State   : state_op_manager; (* OP_Settle und OP_Hold brauchen wir in diesem Projekt nicht *)
    Busy    : BOOL;
    Done    : BOOL;
    Error   : BOOL;
    ErrMsg	: STRING(255);
    
    (* ----------------------------- *)
	(* ----- Sequence Control ------ *)
	(* ----------------------------- *)
    
    start_sequence: BOOL;
    stop_sequence: BOOL;
    coldStart_RPM : REAL;
    
     (* --- Konfiguration --- *)
    current_OP      : OPoint;
    nCurrentOPIndex : INT := 1; (* Aktueller Index in OP_List[1..10] *)
    
END_VAR

VAR_IN_OUT
	IO_User : User_InOut;
	IO_Thermostat : Thermostat;
	IO_OilConditioning: OilConditioning;
	IO_FuelSupply: FuelSupply;
	IO_GlobalOP_List : ARRAY[0..10] OF OPoint;
END_VAR

VAR
	NextState  : state_op_manager;
    LastState  : state_op_manager;
    
    rpm_rampup: FB_RampTON;
    rpm_rampup_time: TIME := T#2m;
    rpm_rampup_Done: BOOL;
    
    prep_settle_timer: TON;
    prep_settle_time: TIME := T#60s;
    bRpmRampAllowed: BOOL := FALSE;
    bNormalPressuresActive: BOOL := FALSE;
    bWaitingForNextOP: BOOL := FALSE; (* TRUE = Pos N+1 leer -> warm in OP_PREP warten *)
    
	bEntry			: BOOL := TRUE;
	bInitDone       : BOOL := FALSE;
END_VAR


(* ----------------------------- *)
(* -------- Enable-Gate -------- *)
(* ----------------------------- *)
IF NOT Enable OR system_state.state = SYS_ERROR OR system_state.state = SYS_STANDBY THEN
	bInitDone              := FALSE;
    State                  := OP_INIT;
    LastState              := OP_INIT;
    Busy                   := FALSE;
    Done                   := FALSE;
    Error                  := FALSE;
    start_sequence         := FALSE;
    stop_sequence          := FALSE;
    rpm_rampup_Done        := FALSE;
    bRpmRampAllowed        := FALSE;
    bNormalPressuresActive := FALSE;
    bWaitingForNextOP      := FALSE;
    nCurrentOPIndex        := 1;
    prep_settle_timer(IN := FALSE, PT := prep_settle_time);
    IO_User.Input.start := FALSE;
    RETURN;
END_IF;

(* ------------------------------------------------ *)
(* Default assignments                              *)
(* ------------------------------------------------ *)
NextState := State;
Busy  := FALSE;
Done  := FALSE;
Error := FALSE;
start_sequence := FALSE;
stop_sequence  := FALSE;
coldStart_RPM := 0.0;
rpm_rampup.bExecute := FALSE;
IO_Thermostat.enable := FALSE;
IO_OilConditioning.enable := FALSE;
IO_FuelSupply.enable := FALSE;

(* ------------------------------------------------ *)
(* Entry-Erkennung                                  *)
(* ------------------------------------------------ *)
bEntry := (State <> LastState);

(* ------------------------------------------------ *)
(* State Machine                                    *)
(* ------------------------------------------------ *)
CASE State OF
	
	OP_INIT:
	    Busy  := FALSE;
		Done  := FALSE;
		Error := FALSE;
	    
	    IF NOT bInitDone THEN
	    
	    ; (* Alle Infos einlesen, ggf Geräte verbinden, Geräte-Status prüfen... *)
	    
	    bInitDone := TRUE;
	    END_IF
	    
	    IF bInitDone THEN
	        NextState := OP_IDLE;
	    END_IF
	    
    OP_IDLE:
	    Busy  := FALSE;
		Done  := FALSE;
		Error := FALSE;
		
    	; (* Warten auf neue Startbedingungen *)
    	(* ------------------------------------------ *)
	    (* Startbedingung prüfen                      *)
	    (* ------------------------------------------ *)
	    Act_CheckStartConditions;
	
    
    OP_PREP:
    	Busy := TRUE;
	    Done := FALSE;
	    Error := FALSE;
	    
	    IO_Thermostat.enable := TRUE;
		IO_OilConditioning.enable := TRUE;
		IO_FuelSupply.enable := TRUE;
	    
	    (* 1. Thermostat SOFORT an: Default >= 60 °C, direkt hoeher falls OP mehr vorgibt *)
	    IF current_OP.Fuel_temperature > coldStart_fuelsupply_min_tempterature THEN
	    	IO_Thermostat.target_setpoint := current_OP.Fuel_temperature;
	    ELSE
	    	IO_Thermostat.target_setpoint := coldStart_fuelsupply_min_tempterature;
	    END_IF;
	    IO_Thermostat.start := TRUE;
	    
	    (* 2. Oelkonditionierung SOFORT an: 1.8 bar bis 55 °C, ab 55 °C -> 2.5 bar (bzw. OP-Sollwert) *)
	    IF (IO_OilConditioning.actualOil_temperature < (coldStart_oil_min_tempterature + 5.0)) THEN
	    	IO_OilConditioning.setOil_pressure := coldStart_oil_pressure;
	    ELSE
	    	IF current_OP.Oil_pressure > normalOperation_oil_pressure THEN
	    		IO_OilConditioning.setOil_pressure := current_OP.Oil_pressure;
	    	ELSE
	    		IO_OilConditioning.setOil_pressure := normalOperation_oil_pressure;
	    	END_IF;
	    END_IF;
	    
	    IO_OilConditioning.setOil_temperature := current_OP.Oil_temperature;
	    IO_OilConditioning.start := TRUE;
	    
	    (* 3. Kraftstoff-Vordruckpumpe SOFORT an: im Kaltstart 2.0 bar Vordruck, nach Kaltstart Betriebsdruck *)
	    IF NOT bNormalPressuresActive THEN
	    	IO_FuelSupply.SVreq := coldStart_fuelsupply_pressure;
	    ELSE
	    	IF current_OP.Fuel_supply_pressure > 0.0 THEN
	    		IO_FuelSupply.SVreq := current_OP.Fuel_supply_pressure;
	    	ELSE
	    		IO_FuelSupply.SVreq := normalOperation_fuelsupply_pressure;
	    	END_IF;
	    END_IF;
	    IO_FuelSupply.start := TRUE;
	    
	    (* 4. Entry-Reset & Drehzahlrampe (0 -> 2000 U/min) ERST starten wenn Vordruck & Oeldruck anliegen! *)
	    IF bEntry THEN
	    	rpm_rampup(bExecute := FALSE);
	    	rpm_rampup_Done        := FALSE;
	    	bRpmRampAllowed        := FALSE;
	    	bNormalPressuresActive := FALSE;
	    	prep_settle_timer(IN := FALSE, PT := prep_settle_time);
	    ELSE
	    	IF IO_FuelSupply.SVreached AND IO_OilConditioning.pressure_SVreached THEN
	    		bRpmRampAllowed := TRUE;
	    	END_IF;

	    	IF bRpmRampAllowed THEN
				rpm_rampup(
				 	bExecute := TRUE,
				 	fStartVal := 0.0,
				 	fTargetVal := coldStart_RPM_settings,
				 	tRampTime := rpm_rampup_time,
				 	fCurrentVal => coldStart_RPM,
				 	bDone => rpm_rampup_Done
				);
			ELSE
				coldStart_RPM   := 0.0;
				rpm_rampup_Done := FALSE;
			END_IF;
		END_IF;
	    
	    (* 5. Falls im Warmhalte-Wartezustand: pruefen ob naechster OP (z. B. Pos 2) jetzt befuellt wurde *)
	    IF bWaitingForNextOP THEN
	    	IF (nCurrentOPIndex >= 1) AND (nCurrentOPIndex <= 10) THEN
	    		IF IO_GlobalOP_List[nCurrentOPIndex].ProfileConfig.bDataReady AND
	    		   NOT IO_GlobalOP_List[nCurrentOPIndex].processed THEN
	    			current_OP := IO_GlobalOP_List[nCurrentOPIndex];
	    			current_OP.ProfileConfig.bProfileValid := TRUE;
	    			bWaitingForNextOP := FALSE;
	    		END_IF;
	    	END_IF;
	    END_IF;

	    (* 6. Umschaltung auf Kraftstoff-Betriebsdruck sobald gueltiger OP anliegt, Oel >= 55 °C, Thermostat auf Soll & Kaltstart-RPM erreicht *)
	    IF (NOT bWaitingForNextOP) AND
	       (IO_OilConditioning.actualOil_temperature >= (coldStart_oil_min_tempterature + 5.0)) AND
	       IO_Thermostat.SVreached AND
	       rpm_rampup_Done THEN
	    	bNormalPressuresActive := TRUE;
	    END_IF;
	    
	    (* 7. Finale Beruhigungszeit (prep_settle_time) wenn alle Betriebs-Sollwerte stabil anliegen *)
	    prep_settle_timer(
	    	IN := (NOT bWaitingForNextOP) AND
	    	      bNormalPressuresActive AND
	    	      IO_Thermostat.SVreached AND
	    	      IO_OilConditioning.pressure_SVreached AND
	    	      IO_FuelSupply.SVreached AND
	    	      rpm_rampup_Done,
	    	PT := prep_settle_time
	    );
	    
	    IF prep_settle_timer.Q THEN
	    	NextState := OP_EXECUTE;
	    END_IF;
	    
	    
    OP_EXECUTE:
	    Busy := TRUE;
	    Done := FALSE;
	    Error := FALSE;
	    
	    IO_Thermostat.enable := TRUE;
		IO_OilConditioning.enable := TRUE;
		IO_FuelSupply.enable := TRUE;
		
	    (* Nockenwellenantrieb-Sequenz im 1-ms-Task starten und Ueberwachen *)
	    IF bEntry THEN
	    	start_sequence := TRUE;
	    ELSIF NOT sequence_active THEN
	    	NextState := OP_FINISHED;
	    END_IF;
	
	OP_FINISHED:
	    Busy := FALSE;
	    Done := TRUE;
	    Error := FALSE;
	    
	    IO_Thermostat.enable := TRUE;
		IO_OilConditioning.enable := TRUE;
	        
	    (* Benzin-Versorgung aus *)
	    IO_FuelSupply.stop := TRUE;
	    
	    (* Nockenwellenantrieb-Sequenz sicher stoppen *)
	    stop_sequence := TRUE;

	    (* Abgeschlossenen OP markieren & Index auf naechste Position weiterschalten *)
	    IF bEntry AND (nCurrentOPIndex >= 1) AND (nCurrentOPIndex <= 10) THEN
	    	IO_GlobalOP_List[nCurrentOPIndex].processed := TRUE;
	    	IF nCurrentOPIndex < 10 THEN
	    		nCurrentOPIndex := nCurrentOPIndex + 1;
	    	END_IF;
	    END_IF;
	    
	    IF IO_User.Input.continuous THEN
	    	(* Naechsten OP pruefen; falls leer, warm in OP_PREP (Kaltstart-Bedingungen) warten *)
	    	Act_CheckStartConditions;
	    	IF NextState <> OP_PREP THEN
	    		bWaitingForNextOP := TRUE;
	    		NextState := OP_PREP;
	    	END_IF;
	    ELSE
	    	(* Cooldown: Thermostat aus, Oelkonditionierung aus *)
	    	IO_Thermostat.stop := TRUE;
	    	IO_OilConditioning.stop := TRUE;
	    END_IF;
	
	OP_ERROR_SHUTDOWN:
	    Error := TRUE;
	    Busy := TRUE;
	    stop_sequence := TRUE;
	
	OP_ERROR:
	    Error := TRUE;
	    Done := TRUE;
	
END_CASE;

(* ------------------------------------------------ *)
(* Global transitions                               *)
(* ------------------------------------------------ *)
IF IO_User.Input.cancel OR Stop THEN
    IF State = OP_ERROR_SHUTDOWN THEN
        NextState := OP_ERROR;
    ELSIF State <> OP_INIT AND State <> OP_ERROR THEN
        NextState := OP_FINISHED;
    END_IF;
    IO_User.Input.start      := FALSE;
    IO_User.Input.continuous := FALSE;
    IO_User.Input.cancel     := FALSE;
END_IF;

IF IO_User.Input.skipOP THEN
    IF State <> OP_INIT AND State <> OP_ERROR THEN
        NextState                := OP_FINISHED;
        IO_User.Input.start      := TRUE;
        IO_User.Input.continuous := TRUE;
    END_IF;
    IO_User.Input.skipOP := FALSE;
END_IF;

(* ------------------------------------------------ *)
(* ---------- Subsystem Error Detection ----------- *)
(* ------------------------------------------------ *)

(* Subsystem Fehler-Ueberwachung fuer Bosch HDP-Pruefstand *)
IF (system_state.alarm OR system_state.error) AND
   State <> OP_ERROR_SHUTDOWN AND
   State <> OP_ERROR AND
   State <> OP_INIT THEN
    NextState := OP_ERROR_SHUTDOWN;
    ErrMsg := 'System Alarm/Error detected - Automatic Shutdown triggered!';
    Act_StateUpdate;
    RETURN;
END_IF;

(* ------------------------------------------------ *)
(* --------- Aktualisierung Statemachine ---------- *)
(* ------------------------------------------------ *)

Act_StateUpdate;

 (* ====== PROGRAMM ENDE ====== *)
END_FUNCTION_BLOCK

ACTIONS
	ACTION Act_StateUpdate
		(* ------------------------------------------------ *)
		(* State update                                     *)
		(* ------------------------------------------------ *)
		LastState := State;
		IF NextState <> State THEN
		    State := NextState;
		END_IF;
	END_ACTION
	
	ACTION Act_CheckStartConditions
		IF (nCurrentOPIndex >= 1) AND (nCurrentOPIndex <= 10) THEN
			IF IO_GlobalOP_List[nCurrentOPIndex].ProfileConfig.bDataReady AND
			   NOT IO_GlobalOP_List[nCurrentOPIndex].processed THEN
				current_OP := IO_GlobalOP_List[nCurrentOPIndex];
				current_OP.ProfileConfig.bProfileValid := TRUE;
				bWaitingForNextOP := FALSE;
				NextState := OP_PREP;
			END_IF;
		END_IF;
	END_ACTION
	
END_ACTIONS
