(********************************************************************************
 * FUNCTION_BLOCK: FB_MASS6000_DP
 * 
 * Beschreibung:
 *   Decodierung und Aufbereitung der PROFIBUS-DP / PROFINET Prozessdaten 
 *   des Coriolis-Massendurchflussmessers Siemens SITRANS FC MASSFLO MASS 6000
 *   über das ADFweb PROFINET/PROFIBUS Gateway HD67604-A1.
 * 
 *   Konfiguration im ADFweb Compositor (SW67604 mit SI0605a8.gsd):
 *   ----------------------------------------------------------------------------
 *   Slot | Messgröße          | Offset (Bytes) | Datentyp               | Standard
 *   ----------------------------------------------------------------------------
 *   1    | Massflow (Masse)   | Byte 0..3      | IEEE-754 Float (Big-E) | kg/s
 *        | Status Massflow    | Byte 4         | PA-Statusbyte (8 Bit)  | >= 16#80 = Good
 *   2    | Volumeflow (Vol.)  | Byte 5..8      | IEEE-754 Float (Big-E) | m³/h
 *        | Status Volumeflow  | Byte 9         | PA-Statusbyte (8 Bit)  | >= 16#80 = Good
 *   3    | Density (Dichte)   | Byte 10..13    | IEEE-754 Float (Big-E) | g/cm³ bzw. kg/l
 *        | Status Density     | Byte 14        | PA-Statusbyte (8 Bit)  | >= 16#80 = Good
 *   4    | Temperature (Temp) | Byte 15..18    | IEEE-754 Float (Big-E) | direkt in °C
 *        | Status Temperature | Byte 19        | PA-Statusbyte (8 Bit)  | >= 16#80 = Good
 * 
 *   Features:
 *     - Variable Einheitenwahl über INT-Inputs (nUnit...) mit zugehörigem STRING-Output.
 *     - Unterstützung von ENUM-Konstanten (E_MassflowUnit, E_VolumeflowUnit, etc.).
 *     - bIgnoreQuality: Ermöglicht das Überbrücken der PA-Quality-Prüfung zu Testzwecken.
 *     - Unveränderte Rohwerte (rRaw...) für Display-Abgleich verfügbar.
 *     - Abwärtskompatible Ausgänge (rMassflow_kgh, rTemperature_degC, etc.) beibehalten.
 ********************************************************************************)
FUNCTION_BLOCK FB_MASS6000_DP
VAR_INPUT
    bEnable             : BOOL := TRUE;             (* Baustein-Aktivierung *)
    bIgnoreQuality      : BOOL := FALSE;            (* TRUE = Valid-Prüfung überspringen, Werte direkt anzeigen *)
    Data                : ARRAY [0..19] OF BYTE;    (* 20-Byte PROFINET Eingangsbereich *)

    (* Konfigurierbare Einheiten-Auswahl *)
    nUnitMassflow       : INT := 0;                 (* 0: kg/h, 1: kg/min, 2: kg/s, 3: g/s, 4: g/min, 5: g/h, 6: t/h *)
    nUnitVolumeflow     : INT := 0;                 (* 0: l/h, 1: l/min, 2: l/s, 3: m³/h, 4: ml/min *)
    nUnitDensity        : INT := 0;                 (* 0: kg/l, 1: g/cm³, 2: kg/m³, 3: g/l *)
    nUnitTemperature    : INT := 0;                 (* 0: °C, 1: K, 2: °F *)
END_VAR

VAR_OUTPUT
    (* Skalierte Messwerte im gewählten Einheitenformat *)
    rMassflow           : REAL := 0.0;              (* Massendurchfluss (entsprechend nUnitMassflow) *)
    sUnitMassflow       : STRING[10] := 'kg/h';     (* Textbezeichnung der gewählten Masseneinheit *)

    rVolumeflow         : REAL := 0.0;              (* Volumendurchfluss (entsprechend nUnitVolumeflow) *)
    sUnitVolumeflow     : STRING[10] := 'l/h';      (* Textbezeichnung der gewählten Volumeneinheit *)

    rDensity            : REAL := 0.0;              (* Dichte (entsprechend nUnitDensity) *)
    sUnitDensity        : STRING[10] := 'kg/l';     (* Textbezeichnung der gewählten Dichteeinheit *)

    rTemperature        : REAL := 0.0;              (* Temperatur (entsprechend nUnitTemperature) *)
    sUnitTemperature    : STRING[10] := '°C';       (* Textbezeichnung der gewählten Temperatureinheit *)

    (* Unskalierte Rohwerte aus dem PROFIBUS-Telegramm *)
    rRawMassflow        : REAL := 0.0;              (* Telegramm-Rohwert Slot 1 (in kg/s) *)
    rRawVolumeflow      : REAL := 0.0;              (* Telegramm-Rohwert Slot 2 (in m³/h) *)
    rRawDensity         : REAL := 0.0;              (* Telegramm-Rohwert Slot 3 (in g/cm³ bzw. kg/l) *)
    rRawTemperature     : REAL := 0.0;              (* Telegramm-Rohwert Slot 4 (direkt in °C) *)

    (* Feste abwärtskompatible Ausgänge für bestehenden Code *)
    rMassflow_kgh       : REAL := 0.0;              (* Massendurchfluss fest in [kg/h] *)
    rVolumeflow_lh      : REAL := 0.0;              (* Volumendurchfluss fest in [l/h] *)
    rDensity_kgl        : REAL := 0.0;              (* Dichte fest in [kg/l] *)
    rTemperature_degC   : REAL := 0.0;              (* Kraftstofftemperatur fest in [°C] *)

    (* PROFIBUS PA Qualitäts-Statusbytes (>= 16#80 = Good) *)
    byStatusMassflow    : BYTE := 16#00;
    byStatusVolumeflow  : BYTE := 16#00;
    byStatusDensity     : BYTE := 16#00;
    byStatusTemperature : BYTE := 16#00;

    bMassflowValid      : BOOL := FALSE;            (* Massflow-Status OK *)
    bVolumeflowValid    : BOOL := FALSE;            (* Volumeflow-Status OK *)
    bDensityValid       : BOOL := FALSE;            (* Density-Status OK *)
    bTemperatureValid   : BOOL := FALSE;            (* Temperature-Status OK *)
    bAllValid           : BOOL := FALSE;            (* Alle 4 Messwerte gültig *)

    (* Gebuendelte Ausgangsstruktur fuer User.Output / HMI *)
    stOutput            : ST_MASS6000_Output;
END_VAR

VAR
    dwRawFloat          : DWORD;
    pRealHelper         : POINTER TO REAL;
END_VAR

IF NOT bEnable THEN
    rMassflow           := 0.0;
    rVolumeflow         := 0.0;
    rDensity            := 0.0;
    rTemperature        := 0.0;
    rRawMassflow        := 0.0;
    rRawVolumeflow      := 0.0;
    rRawDensity         := 0.0;
    rRawTemperature     := 0.0;
    rMassflow_kgh       := 0.0;
    rVolumeflow_lh      := 0.0;
    rDensity_kgl        := 0.0;
    rTemperature_degC   := 0.0;
    bMassflowValid      := FALSE;
    bVolumeflowValid    := FALSE;
    bDensityValid       := FALSE;
    bTemperatureValid   := FALSE;
    bAllValid           := FALSE;
    stOutput.rMassflow_kgh     := 0.0;
    stOutput.rVolumeflow_lh    := 0.0;
    stOutput.rDensity_kgl      := 0.0;
    stOutput.rTemperature_degC := 0.0;
    stOutput.bMassflowValid    := FALSE;
    stOutput.bAllValid         := FALSE;
    RETURN;
END_IF;

pRealHelper := ADR(dwRawFloat);

(* ============================================================================ *)
(* 1. Massflow (Slot 1: Byte 0..3: IEEE-754 Big-Endian Float, Byte 4: Status)   *)
(* ============================================================================ *)
dwRawFloat := SHL(BYTE_TO_DWORD(Data[0]), 24) OR
              SHL(BYTE_TO_DWORD(Data[1]), 16) OR
              SHL(BYTE_TO_DWORD(Data[2]), 8)  OR
              BYTE_TO_DWORD(Data[3]);

byStatusMassflow := Data[4];
bMassflowValid   := (byStatusMassflow AND 16#80) = 16#80; (* PA Quality: Good *)

IF bMassflowValid OR bIgnoreQuality THEN
    rRawMassflow  := pRealHelper^;
    rMassflow_kgh := rRawMassflow * 3600.0;

    CASE nUnitMassflow OF
        0: (* kg/h *)
            rMassflow     := rRawMassflow * 3600.0;
            sUnitMassflow := 'kg/h';
        1: (* kg/min *)
            rMassflow     := rRawMassflow * 60.0;
            sUnitMassflow := 'kg/min';
        2: (* kg/s *)
            rMassflow     := rRawMassflow;
            sUnitMassflow := 'kg/s';
        3: (* g/s *)
            rMassflow     := rRawMassflow * 1000.0;
            sUnitMassflow := 'g/s';
        4: (* g/min *)
            rMassflow     := rRawMassflow * 60000.0;
            sUnitMassflow := 'g/min';
        5: (* g/h *)
            rMassflow     := rRawMassflow * 3600000.0;
            sUnitMassflow := 'g/h';
        6: (* t/h *)
            rMassflow     := rRawMassflow * 3.6;
            sUnitMassflow := 't/h';
    ELSE
        rMassflow     := rRawMassflow * 3600.0;
        sUnitMassflow := 'kg/h';
    END_CASE;
ELSE
    rRawMassflow  := 0.0;
    rMassflow     := 0.0;
    rMassflow_kgh := 0.0;
END_IF;

(* ============================================================================ *)
(* 2. Volumeflow (Slot 2: Byte 5..8: IEEE-754 Big-Endian Float, Byte 9: Status) *)
(* ============================================================================ *)
dwRawFloat := SHL(BYTE_TO_DWORD(Data[5]), 24) OR
              SHL(BYTE_TO_DWORD(Data[6]), 16) OR
              SHL(BYTE_TO_DWORD(Data[7]), 8)  OR
              BYTE_TO_DWORD(Data[8]);

byStatusVolumeflow := Data[9];
bVolumeflowValid   := (byStatusVolumeflow AND 16#80) = 16#80;

IF bVolumeflowValid OR bIgnoreQuality THEN
    rRawVolumeflow := pRealHelper^;
    rVolumeflow_lh := rRawVolumeflow * 1000.0;

    CASE nUnitVolumeflow OF
        0: (* l/h *)
            rVolumeflow     := rRawVolumeflow * 1000.0;
            sUnitVolumeflow := 'l/h';
        1: (* l/min *)
            rVolumeflow     := (rRawVolumeflow * 1000.0) / 60.0;
            sUnitVolumeflow := 'l/min';
        2: (* l/s *)
            rVolumeflow     := (rRawVolumeflow * 1000.0) / 3600.0;
            sUnitVolumeflow := 'l/s';
        3: (* m³/h *)
            rVolumeflow     := rRawVolumeflow;
            sUnitVolumeflow := 'm³/h';
        4: (* ml/min *)
            rVolumeflow     := (rRawVolumeflow * 1000000.0) / 60.0;
            sUnitVolumeflow := 'ml/min';
    ELSE
        rVolumeflow     := rRawVolumeflow * 1000.0;
        sUnitVolumeflow := 'l/h';
    END_CASE;
ELSE
    rRawVolumeflow := 0.0;
    rVolumeflow    := 0.0;
    rVolumeflow_lh := 0.0;
END_IF;

(* ============================================================================ *)
(* 3. Density (Slot 3: Byte 10..13: IEEE-754 Big-Endian Float, Byte 14: Status)  *)
(* ============================================================================ *)
dwRawFloat := SHL(BYTE_TO_DWORD(Data[10]), 24) OR
              SHL(BYTE_TO_DWORD(Data[11]), 16) OR
              SHL(BYTE_TO_DWORD(Data[12]), 8)  OR
              BYTE_TO_DWORD(Data[13]);

byStatusDensity := Data[14];
bDensityValid   := (byStatusDensity AND 16#80) = 16#80;

IF bDensityValid OR bIgnoreQuality THEN
    rRawDensity  := pRealHelper^ / 1000.0;
    rDensity_kgl := rRawDensity;

    CASE nUnitDensity OF
        0: (* kg/l *)
            rDensity     := rRawDensity;
            sUnitDensity := 'kg/l';
        1: (* g/cm³ *)
            rDensity     := rRawDensity;
            sUnitDensity := 'g/cm³';
        2: (* kg/m³ *)
            rDensity     := rRawDensity * 1000.0;
            sUnitDensity := 'kg/m³';
        3: (* g/l *)
            rDensity     := rRawDensity * 1000.0;
            sUnitDensity := 'g/l';
    ELSE
        rDensity     := rRawDensity;
        sUnitDensity := 'kg/l';
    END_CASE;
ELSE
    rRawDensity  := 0.0;
    rDensity     := 0.0;
    rDensity_kgl := 0.0;
END_IF;

(* ============================================================================ *)
(* 4. Temperature (Slot 4: Byte 15..18: IEEE-754 Big-Endian Float, Byte 19)     *)
(* ============================================================================ *)
dwRawFloat := SHL(BYTE_TO_DWORD(Data[15]), 24) OR
              SHL(BYTE_TO_DWORD(Data[16]), 16) OR
              SHL(BYTE_TO_DWORD(Data[17]), 8)  OR
              BYTE_TO_DWORD(Data[18]);

byStatusTemperature := Data[19];
bTemperatureValid   := (byStatusTemperature AND 16#80) = 16#80;

IF bTemperatureValid OR bIgnoreQuality THEN
    rRawTemperature   := pRealHelper^; (* Wird vom MASS 6000 direkt in °C gesendet *)
    rTemperature_degC := rRawTemperature;

    CASE nUnitTemperature OF
        0: (* °C *)
            rTemperature     := rRawTemperature;
            sUnitTemperature := '°C';
        1: (* K *)
            rTemperature     := rRawTemperature + 273.15;
            sUnitTemperature := 'K';
        2: (* °F *)
            rTemperature     := (rRawTemperature * 1.8) + 32.0;
            sUnitTemperature := '°F';
    ELSE
        rTemperature     := rRawTemperature;
        sUnitTemperature := '°C';
    END_CASE;
ELSE
    rRawTemperature   := 0.0;
    rTemperature      := 0.0;
    rTemperature_degC := 0.0;
END_IF;

(* Gesamt-Gültigkeitsbit *)
bAllValid := (bMassflowValid AND bVolumeflowValid AND bDensityValid AND bTemperatureValid) OR bIgnoreQuality;

(* Gebuendelte Ausgangsstruktur aktualisieren *)
stOutput.rMassflow_kgh     := rMassflow_kgh;
stOutput.rVolumeflow_lh    := rVolumeflow_lh;
stOutput.rDensity_kgl      := rDensity_kgl;
stOutput.rTemperature_degC := rTemperature_degC;
stOutput.bMassflowValid    := bMassflowValid;
stOutput.bAllValid         := bAllValid;

END_FUNCTION_BLOCK
