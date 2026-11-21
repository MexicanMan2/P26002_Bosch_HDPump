FUNCTION_BLOCK FB_FuelTank
VAR_IN_OUT
	fbIO_FuelTank : FuelTank;                  (* Tank-Datenstruktur *)
END_VAR

VAR_INPUT
	Enable      : BOOL;                  (* Globale Freigabe aus MAIN *)
	Level      : REAL;                  (* Skaliertes Gewicht der Wägezelle aus FB_AnalogSensor *)
	DefaultName : STRING(30) := '';      (* Technischer Name als Fallback *)
END_VAR

VAR_OUTPUT
	TankFullWarning : BOOL;              (* TRUE wenn Füllstand >= max_limit_value *)
	TankLowWarning: BOOL;              (* TRUE wenn Füllstand <= 20 % *)
	TankEmptyAlarm: BOOL;              (* TRUE wenn Füllstand <= min_limit_value *)
END_VAR

VAR
	display_name : STRING(30);
	level_full   : BOOL;
	level_high   : BOOL;
	level_low    : BOOL;
	level_empty  : BOOL;
	level_range  : REAL;
	ton_full     : TON;                  (* Entprellung für Voll-Meldung *)
	ton_empty    : TON;                  (* Entprellung für Leer-Meldung *)
END_VAR

(* 1. Namens-Handling *)
IF fbIO_FuelTank.Config.name = '' THEN
	fbIO_FuelTank.Config.name := DefaultName;
END_IF;

IF fbIO_FuelTank.Config.name <> '' THEN
	display_name := fbIO_FuelTank.Config.name;
ELSE
	display_name := 'FuelTank';
END_IF;

(* 2. Messwert übernehmen *)
fbIO_FuelTank.AV_value := Level;

(* 3. Relativen Füllstand in % berechnen (0..100 %) *)
level_range := fbIO_FuelTank.Config.max_limit_value - fbIO_FuelTank.Config.min_limit_value;
IF level_range > 0.0 THEN
	IF Level <= fbIO_FuelTank.Config.min_limit_value THEN
		fbIO_FuelTank.RV_level := 0;
	ELSIF Level >= fbIO_FuelTank.Config.max_limit_value THEN
		fbIO_FuelTank.RV_level := 100;
	ELSE
		fbIO_FuelTank.RV_level := REAL_TO_INT(((Level - fbIO_FuelTank.Config.min_limit_value) / level_range) * 100.0);
	END_IF;
ELSE
	fbIO_FuelTank.RV_level := 0;
END_IF;

(* 4. Füllstandsüberwachung mit Entprellung *)
level_full := (Level >= fbIO_FuelTank.Config.max_limit_value) AND (fbIO_FuelTank.Config.max_limit_value > 0.0);

ton_full(IN := level_full, PT := T#2s); (* 2 Sekunden Entprellung gegen Schwappen *)

level_high := (fbIO_FuelTank.RV_level >= 80);

fbIO_FuelTank.tank_full_warning := ton_full.Q;
TankFullWarning          := ton_full.Q;

level_empty := (Level <= fbIO_FuelTank.Config.min_limit_value) AND (fbIO_FuelTank.Config.min_limit_value >= 0.0);

ton_empty(IN := level_empty, PT := T#2s); (* 2 Sekunden Entprellung gegen Schwappen *)

level_low := (fbIO_FuelTank.RV_level <= 20);
fbIO_FuelTank.tank_low_warning := level_low;

fbIO_FuelTank.tank_empty_alarm := ton_empty.Q;
TankEmptyAlarm          := ton_empty.Q;

(* 5. Status & Statustext setzen *)
(* 0: Leer/OK, 1: Füllstand hoch (> 80%), 2: Behälter voll / Bitte leeren *)
IF NOT Enable THEN
	fbIO_FuelTank.state      := 0;
	fbIO_FuelTank.status_msg := CONCAT(display_name, ': Deaktiviert');
ELSIF ton_full.Q THEN
	fbIO_FuelTank.state      := 2;
	fbIO_FuelTank.status_msg := CONCAT(display_name, ': Behaelter VOLL! Bitte leeren.');
ELSIF level_high THEN
	fbIO_FuelTank.state      := 1;
	fbIO_FuelTank.status_msg := CONCAT(display_name, ': Fuellstand hoch (> 80%)');
ELSIF level_low THEN
	fbIO_FuelTank.state      := 3;
	fbIO_FuelTank.status_msg := CONCAT(display_name, ': Fuellstand niedrig (< 20%)');
ELSIF ton_empty.Q THEN
	fbIO_FuelTank.state      := 4;
	fbIO_FuelTank.status_msg := CONCAT(display_name, ': Fuellstand leer! Bitte nachfüllen.');
ELSE
	fbIO_FuelTank.state      := 0;
	fbIO_FuelTank.status_msg := CONCAT(display_name, ': Fuellstand OK');
END_IF;

END_FUNCTION_BLOCK
