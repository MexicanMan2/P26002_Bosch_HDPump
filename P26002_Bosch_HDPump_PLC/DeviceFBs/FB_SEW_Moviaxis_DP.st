(********************************************************************************
 * FUNCTION_BLOCK: FB_SEW_Moviaxis_DP
 * 
 * Beschreibung:
 *   Decodierung und Codierung der PROFIBUS-DP / PROFINET Prozessdaten 
 *   des SEW MOVIAXIS Servoverstärkers über das ADFweb PROFINET/PROFIBUS 
 *   Gateway HD67604-A1 (GSD-Datei: SEW_6006.GSD, Modul: 4 PD / 4 Worte).
 * 
 *   Konfiguration im ADFweb Compositor (SW67604 mit SEW_6006.GSD):
 *   ----------------------------------------------------------------------------
 *   Eingangs-Rohdaten (Umrichter -> SPS, 8 Byte / 4 Worte):
 *     Slot | Prozessdatum         | Offset (Bytes) | Datentyp | Beschreibung
 *     --------------------------------------------------------------------------
 *     1    | PE 1: Statuswort     | Byte 0..1      | WORD     | Statuswort 1
 *     2    | PE 2: Ist-Drehzahl   | Byte 2..3      | INT      | Motoristdrehzahl [U/min]
 *     3    | PE 3: Ist-Strom      | Byte 4..5      | INT      | Motorstrom / Last
 *     4    | PE 4: Diagnose       | Byte 6..7      | WORD     | Fehler- / Diagnosecode
 * 
 *   Ausgangs-Rohdaten (SPS -> Umrichter, 8 Byte / 4 Worte):
 *     Slot | Prozessdatum         | Offset (Bytes) | Datentyp | Beschreibung
 *     --------------------------------------------------------------------------
 *     1    | PA 1: Steuerwort     | Byte 0..1      | INT/WORD | Aktion (20: Links, 12: Rechts, 32: Reset, 0: Stopp)
 *     2    | PA 2: Soll-Drehzahl  | Byte 2..3      | INT      | Motordrehzahl [U/min]
 *     3    | PA 3: Beschleunigung | Byte 4..5      | INT      | Rampe [U/s] (Standard 500)
 *     4    | PA 4: Ruck           | Byte 6..7      | INT      | Ruckvorgabe (fest 0)
 * 
 *   Features:
 *     - Automatische Konvertierung zwischen PROFINET-Rohbytes und 16-Bit-Prozessdaten.
 *     - Standardmäßig Big-Endian (Motorola-Format für PROFIBUS/PROFINET).
 *     - Konfigurierbarer Byte-Swap (bSwapBytes) für Gateway-Optionen.
 *     - Statusauswertung & Bereitstellung skalierter Werte (Nockenwelle, Motor).
 *     - Modulare Aktionen: ACT_Read (Empfang) und ACT_Write (Senden) separat
 *       oder im Standard-Zyklus aufrufbar.
 ********************************************************************************)
FUNCTION_BLOCK FB_SEW_Moviaxis_DP
VAR_INPUT
    bEnable             : BOOL := TRUE;             (* Baustein-Aktivierung *)
    bSwapBytes          : BOOL := FALSE;            (* FALSE = Big-Endian (Standard Profinet), TRUE = Little-Endian / Swap *)
    fGearRatio          : REAL := 1.43;             (* Getriebe-Übersetzung (Motor : Nockenwelle = 1 : 1.43) *)

    (* --- PROFINET Rohdaten-Eingang vom Gateway (Umrichter -> SPS, 8 Byte) --- *)
    RawDataIn           : ARRAY [0..7] OF BYTE;     (* PE 1..4 als Rohbytes *)

    (* --- Sollwerte von FB_ProfibusDrive / Applikation (SPS -> Umrichter) --- *)
    nActionCode         : INT := 0;                 (* PA 1: Steuerwort / Aktion (20: Links, 12: Rechts, 32: Reset, 0: Stopp) *)
    nSpeedSetpoint      : INT := 0;                 (* PA 2: Motordrehzahl [U/min] *)
    nRampAccel          : INT := 500;               (* PA 3: Beschleunigung [U/s] *)
    nRuck               : INT := 0;                 (* PA 4: Ruck (fest 0) *)
END_VAR

VAR_OUTPUT
    (* --- PROFINET Rohdaten-Ausgang an Gateway (SPS -> Umrichter, 8 Byte) --- *)
    RawDataOut          : ARRAY [0..7] OF BYTE;     (* PA 1..4 als Rohbytes *)

    (* --- Entpackte Prozessdaten für FB_ProfibusDrive / PRG_RPM_Control_1ms --- *)
    nStatusWord         : WORD := 16#0000;          (* PE 1: Statuswort Umrichter *)
    nActualSpeed        : INT := 0;                 (* PE 2: Motor-Istdrehzahl [U/min] *)
    nActualCurrent      : INT := 0;                 (* PE 3: Motor-Iststrom *)
    nDiagInfo           : WORD := 16#0000;          (* PE 4: Diagnose / Fehlercode *)

    (* --- Berechnete Prozessgrößen & Statusflags --- *)
    rActualRpmMotor     : REAL := 0.0;              (* Motor-Istdrehzahl [U/min] *)
    rActualRpmNW        : REAL := 0.0;              (* Nockenwellen-Istdrehzahl [U/min] *)
    rActualCurrent      : REAL := 0.0;              (* Motorstrom als REAL *)
    bReady              : BOOL := FALSE;            (* Umrichter betriebsbereit *)
    bError              : BOOL := FALSE;            (* Umrichter meldet Störung *)
    nErrorCode          : INT := 0;                 (* Diagnosecode als INT *)
    sStatusMsg          : STRING[60] := 'Init';     (* Klartext-Status *)
END_VAR

VAR
    wHigh               : WORD;
    wLow                : WORD;
    wTemp               : WORD;
    i                   : INT;
END_VAR

IF NOT bEnable THEN
    FOR i := 0 TO 7 DO
        RawDataOut[i] := 0;
    END_FOR;
    nStatusWord     := 16#0000;
    nActualSpeed    := 0;
    nActualCurrent  := 0;
    nDiagInfo       := 16#0000;
    rActualRpmMotor := 0.0;
    rActualRpmNW    := 0.0;
    rActualCurrent  := 0.0;
    bReady          := FALSE;
    bError          := FALSE;
    nErrorCode      := 0;
    sStatusMsg      := 'Deaktiviert';
    RETURN;
END_IF;

ACT_Read;
ACT_Write;

END_FUNCTION_BLOCK

ACTIONS

ACTION ACT_Read
    (* ======================================================================== *)
    (* 1. Rohdaten (PE 1..4) empfangen und decodieren                           *)
    (* ======================================================================== *)
    IF NOT bSwapBytes THEN
        (* Standard Big-Endian (Motorola): Byte 0 = High, Byte 1 = Low *)
        wHigh := BYTE_TO_WORD(RawDataIn[0]);
        wLow  := BYTE_TO_WORD(RawDataIn[1]);
        nStatusWord := SHL(wHigh, 8) OR wLow;

        wHigh := BYTE_TO_WORD(RawDataIn[2]);
        wLow  := BYTE_TO_WORD(RawDataIn[3]);
        nActualSpeed := WORD_TO_INT(SHL(wHigh, 8) OR wLow);

        wHigh := BYTE_TO_WORD(RawDataIn[4]);
        wLow  := BYTE_TO_WORD(RawDataIn[5]);
        nActualCurrent := WORD_TO_INT(SHL(wHigh, 8) OR wLow);

        wHigh := BYTE_TO_WORD(RawDataIn[6]);
        wLow  := BYTE_TO_WORD(RawDataIn[7]);
        nDiagInfo := SHL(wHigh, 8) OR wLow;
    ELSE
        (* Little-Endian / Byte-Swap: Byte 0 = Low, Byte 1 = High *)
        wLow  := BYTE_TO_WORD(RawDataIn[0]);
        wHigh := BYTE_TO_WORD(RawDataIn[1]);
        nStatusWord := SHL(wHigh, 8) OR wLow;

        wLow  := BYTE_TO_WORD(RawDataIn[2]);
        wHigh := BYTE_TO_WORD(RawDataIn[3]);
        nActualSpeed := WORD_TO_INT(SHL(wHigh, 8) OR wLow);

        wLow  := BYTE_TO_WORD(RawDataIn[4]);
        wHigh := BYTE_TO_WORD(RawDataIn[5]);
        nActualCurrent := WORD_TO_INT(SHL(wHigh, 8) OR wLow);

        wLow  := BYTE_TO_WORD(RawDataIn[6]);
        wHigh := BYTE_TO_WORD(RawDataIn[7]);
        nDiagInfo := SHL(wHigh, 8) OR wLow;
    END_IF;

    (* ======================================================================== *)
    (* 2. Physikalische Prozesswerte berechnen                                  *)
    (* ======================================================================== *)
    rActualRpmMotor := INT_TO_REAL(nActualSpeed);
    IF fGearRatio > 0.0 THEN
        rActualRpmNW := rActualRpmMotor * fGearRatio;
    ELSE
        rActualRpmNW := rActualRpmMotor;
    END_IF;
    rActualCurrent := INT_TO_REAL(nActualCurrent);

    (* ======================================================================== *)
    (* 3. Status- und Diagnoseauswertung (SEW ZSW1: Bit 1 = Bereit, Bit 5 = Fehler) *)
    (* ======================================================================== *)
    (* SEW Statuswort 1: Bit 0 = Freigabe/Bereit, Bit 1 = Stoerung, Bit 2 = Endstufe, Bit 3 = Bremse *)
    bReady := (nStatusWord AND 16#0001) <> 16#0000;
    bError := (nStatusWord AND 16#0002) <> 16#0000;
    nErrorCode := WORD_TO_INT(nDiagInfo);

    IF bError THEN
        sStatusMsg := 'Stoerung Umrichter';
    ELSIF bReady THEN
        IF ABS(rActualRpmMotor) > 5.0 THEN
            sStatusMsg := 'Antrieb in Betrieb';
        ELSE
            sStatusMsg := 'Antrieb Bereit';
        END_IF;
    ELSE
        sStatusMsg := 'Nicht Bereit / Gesperrt';
    END_IF;
END_ACTION

ACTION ACT_Write
    (* ======================================================================== *)
    (* 4. Sollwerte (PA 1..4) in PROFINET Ausgangs-Rohdaten codieren            *)
    (* ======================================================================== *)
    IF NOT bSwapBytes THEN
        (* Standard Big-Endian (Motorola): Byte 0 = High, Byte 1 = Low *)
        (* PA 1: Steuerwort / Aktion *)
        wTemp := INT_TO_WORD(nActionCode);
        RawDataOut[0] := WORD_TO_BYTE(SHR(wTemp, 8) AND 16#00FF);
        RawDataOut[1] := WORD_TO_BYTE(wTemp AND 16#00FF);

        (* PA 2: Motordrehzahl *)
        wTemp := INT_TO_WORD(nSpeedSetpoint);
        RawDataOut[2] := WORD_TO_BYTE(SHR(wTemp, 8) AND 16#00FF);
        RawDataOut[3] := WORD_TO_BYTE(wTemp AND 16#00FF);

        (* PA 3: Beschleunigung *)
        wTemp := INT_TO_WORD(nRampAccel);
        RawDataOut[4] := WORD_TO_BYTE(SHR(wTemp, 8) AND 16#00FF);
        RawDataOut[5] := WORD_TO_BYTE(wTemp AND 16#00FF);

        (* PA 4: Ruck *)
        wTemp := INT_TO_WORD(nRuck);
        RawDataOut[6] := WORD_TO_BYTE(SHR(wTemp, 8) AND 16#00FF);
        RawDataOut[7] := WORD_TO_BYTE(wTemp AND 16#00FF);
    ELSE
        (* Little-Endian / Byte-Swap: Byte 0 = Low, Byte 1 = High *)
        wTemp := INT_TO_WORD(nActionCode);
        RawDataOut[0] := WORD_TO_BYTE(wTemp AND 16#00FF);
        RawDataOut[1] := WORD_TO_BYTE(SHR(wTemp, 8) AND 16#00FF);

        wTemp := INT_TO_WORD(nSpeedSetpoint);
        RawDataOut[2] := WORD_TO_BYTE(wTemp AND 16#00FF);
        RawDataOut[3] := WORD_TO_BYTE(SHR(wTemp, 8) AND 16#00FF);

        wTemp := INT_TO_WORD(nRampAccel);
        RawDataOut[4] := WORD_TO_BYTE(wTemp AND 16#00FF);
        RawDataOut[5] := WORD_TO_BYTE(SHR(wTemp, 8) AND 16#00FF);

        wTemp := INT_TO_WORD(nRuck);
        RawDataOut[6] := WORD_TO_BYTE(wTemp AND 16#00FF);
        RawDataOut[7] := WORD_TO_BYTE(SHR(wTemp, 8) AND 16#00FF);
    END_IF;
END_ACTION

END_ACTIONS
