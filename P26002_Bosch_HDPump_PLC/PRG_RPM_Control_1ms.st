(********************************************************************************
 * PROGRAM: PRG_RPM_Control_1ms
 * 
 * Beschreibung:
 *   Echtzeit-Hauptprogramm für die Motoransteuerung im 1-ms-Echtzeittask.
 *   - Entkoppelte Task-Schnittstelle über Drive_IF (Drive_Cmd / Drive_Status)
 *   - Profilberechnung je nach Auswahl:
 *       PROFILE_TRIANGLE   : Dreiecksprofil (FB_TriangleProfile)
 *       PROFILE_SINE       : Sinusprofil mit Phasenversatz (FB_SineProfile)
 *       PROFILE_ARRAY_10MS : 10-ms-OPC-UA-Profil (FB_ArrayProfile)
 *   - Sequenzüberwachung mit Zähler- und Zeitabschaltung (FB_SequenceController)
 *   - Profibus-Telegrammausgabe an den SEW MOVIAXIS Umrichter (FB_ProfibusDrive)
 *   - Direkte Bereitstellung der Ist-/Solldrehzahl für den CAN-Task (CAN_IF.Tx)
 ********************************************************************************)
PROGRAM PRG_RPM_Control_1ms
VAR
    (* --- Baustein-Instanzen --- *)
    fbSeq               : FB_SequenceController;
    fbTriangle          : FB_TriangleProfile;
    fbSine              : FB_SineProfile;
    fbArrayPlayer       : FB_ArrayProfile;
    fbDrive             : FB_ProfibusDrive;
    fbSEW_DP            : FB_SEW_Moviaxis_DP;

    (* --- Interne Signale --- *)
    fCurrentRpm         : REAL;
    fTargetRpm          : REAL;
    fActualRpmNW        : REAL;
    bLapSignal          : BOOL;
    bLapTriggerOut      : BOOL;
    bDriveReadyOut      : BOOL;
    bDriveErrorOut      : BOOL;

    (* --- PROFINET / PROFIBUS I/O Rohdaten (Slot 4: SEW MOVIAXIS, GSD: SEW_6006.GSD) --- *)
    sew_raw_input       : ARRAY [0..7] OF BYTE; (* Eingang vom Gateway (PE 1..4), später z.B. AT %I* *)
    sew_raw_output      : ARRAY [0..7] OF BYTE; (* Ausgang an das Gateway (PA 1..4), später z.B. AT %Q* *)

    (* Entpackte Prozessdaten für FB_ProfibusDrive *)
    q_SEW_Action        : INT := 0;   (* PA 1: Aktion (20 = Linkslauf, 32 = Reset, 0 = Stopp) *)
    q_SEW_SpeedSetpoint : INT := 0;   (* PA 2: Motordrehzahl = Nockenwellendrehzahl / 1.43 *)
    q_SEW_Accel         : INT := 500; (* PA 3: Beschleunigung [U/s] *)
    q_SEW_Ruck          : INT := 0;   (* PA 4: Ruck (fest 0) *)

    i_SEW_StatusWord    : WORD := 16#0000; (* PE 1: Statuswort Umrichter *)
    i_SEW_ActualSpeed   : INT := 0;        (* PE 2: Motor-Istdrehzahl *)
    i_SEW_ActualCurrent : INT := 0;        (* PE 3: Motorstrom *)
    i_SEW_DiagInfo      : WORD := 16#0000; (* PE 4: Diagnose / Fehlercode *)
END_VAR

(* 0. PROFINET Rohdaten von Umrichter einlesen und decodieren *)
fbSEW_DP.RawDataIn := PN_1_4_Input_byte;
fbSEW_DP.ACT_Read;
i_SEW_StatusWord    := fbSEW_DP.nStatusWord;
i_SEW_ActualSpeed   := fbSEW_DP.nActualSpeed;
i_SEW_ActualCurrent := fbSEW_DP.nActualCurrent;
i_SEW_DiagInfo      := fbSEW_DP.nDiagInfo;

(* 1. Profilberechnung je nach Auswahl in Drive_IF.Cmd *)
CASE Drive_IF.Cmd.eProfileType OF
    PROFILE_TRIANGLE:
        fbTriangle(
            bExecute     := fbSeq.bSequenceActive,
            stConfig     := Drive_IF.Cmd.stProfileConfig.TriangleConfig,
            tCycleTime   := T#1ms,
            fRpmOut      => fCurrentRpm,
            bLapFinished => bLapSignal
        );

    PROFILE_SINE:
        fbSine(
            bExecute     := fbSeq.bSequenceActive,
            stConfig     := Drive_IF.Cmd.stProfileConfig.SineConfig,
            tCycleTime   := T#1ms,
            fRpmOut      => fCurrentRpm,
            bLapFinished => bLapSignal
        );

    PROFILE_ARRAY_10MS:
        fbArrayPlayer(
            bExecute       := fbSeq.bSequenceActive,
            nPointsInLap   := Drive_IF.Cmd.stProfileConfig.FreeConfig.nPointsCount,
            aLapDataBuffer := aLapData,
            fRpmOut        => fCurrentRpm,
            bLapFinished   => bLapSignal
        );
END_CASE;

(* 2. Sequenz-Controller *)
fbSeq(
    bStart              := Drive_IF.Cmd.bStartSequence,
    bStop               := Drive_IF.Cmd.bStopSequence,
    eEndMode            := Drive_IF.Cmd.stProfileConfig.eEndMode,
    nTargetLaps         := Drive_IF.Cmd.stProfileConfig.nLaps,
    tTargetDuration     := Drive_IF.Cmd.stProfileConfig.tDuration,
    tLapPulseDuration   := T#50ms,
    bLapFinishedSignal  := bLapSignal,
    tCycleTime          := T#1ms,
    bSequenceActive     => Drive_IF.Status.bSequenceActive,
    bLapTrigger         => bLapTriggerOut,
    nCompletedLaps      => Drive_IF.Status.nCompletedLaps,
    tElapsedTime        => Drive_IF.Status.tElapsedTime
);

(* 3. Sollwert-Umschaltung für Frequenzumrichter *)
IF NOT Drive_IF.Cmd.bEnable THEN
    fTargetRpm := 0.0;
    fbDrive.bEnable := FALSE;
ELSIF fbSeq.bSequenceActive THEN
    fTargetRpm := fCurrentRpm;
    fbDrive.bEnable := TRUE;
ELSIF Drive_IF.Cmd.fColdStartRpm > 0.0 THEN
    fTargetRpm := Drive_IF.Cmd.fColdStartRpm;
    fbDrive.bEnable := TRUE;
ELSIF Drive_IF.Cmd.fTargetRpmManual > 0.0 THEN
    fTargetRpm := Drive_IF.Cmd.fTargetRpmManual;
    fbDrive.bEnable := TRUE;
ELSE
    fTargetRpm := 0.0;
    fbDrive.bEnable := FALSE;
END_IF;

(* 4. Antriebsbaustein SEW MOVIAXIS aufrufen *)
fbDrive(
    bEnable             := fbDrive.bEnable,
    bReset              := Drive_IF.Cmd.bResetDrive,
    bDirectionReverse   := Drive_IF.Cmd.bDirectionReverse,
    fRpmSetpoint        := fTargetRpm,
    fRampAccel          := Drive_IF.Cmd.fRampAccel,
    fGearRatio          := 1.43,
    i_nStatusWord       := i_SEW_StatusWord,
    i_nActualSpeed      := i_SEW_ActualSpeed,
    i_nActualCurrent    := i_SEW_ActualCurrent,
    i_nDiagInfo         := i_SEW_DiagInfo,
    q_nActionCode       => q_SEW_Action,
    q_nSpeedSetpoint    => q_SEW_SpeedSetpoint,
    q_nRampAccel        => q_SEW_Accel,
    q_nRuck             => q_SEW_Ruck,
    rActualRpmNW        => fActualRpmNW,
    bDriveReady         => bDriveReadyOut,
    bDriveError         => bDriveErrorOut
);

(* 4.1 Sollwerte in PROFINET Ausgangs-Rohdaten encodieren *)
fbSEW_DP.nActionCode    := q_SEW_Action;
fbSEW_DP.nSpeedSetpoint := q_SEW_SpeedSetpoint;
fbSEW_DP.nRampAccel     := q_SEW_Accel;
fbSEW_DP.nRuck          := q_SEW_Ruck;
fbSEW_DP.ACT_Write;
PN_1_4_Output_byte          := fbSEW_DP.RawDataOut;

(* 5. Rückmeldungen in Drive_IF.Status schreiben *)
Drive_IF.Status.bDriveReady       := bDriveReadyOut;
Drive_IF.Status.bDriveError       := bDriveErrorOut;
Drive_IF.Status.bLapTrigger       := bLapTriggerOut;
Drive_IF.Status.fCurrentRpm       := fCurrentRpm;
Drive_IF.Status.fTargetRpm        := fTargetRpm;
Drive_IF.Status.rActualRpmNW      := fActualRpmNW;
Drive_IF.Status.rActualRpmMotor   := fbDrive.rActualRpmMotor;
Drive_IF.Status.rActualCurrent    := INT_TO_REAL(fbDrive.i_nActualCurrent);

(* 6. Direkte Übergabe an CAN-Interface (10 ms Task) *)
CAN_IF.Tx.rSet_RPM                := fTargetRpm;
CAN_IF.Tx.rActual_RPM             := fActualRpmNW;
CAN_IF.Tx.bValid_RPM              := bDriveReadyOut AND NOT bDriveErrorOut;
CAN_IF.Tx.nCounter_LAP            := UDINT_TO_USINT(Drive_IF.Status.nCompletedLaps MOD 256);

END_PROGRAM
