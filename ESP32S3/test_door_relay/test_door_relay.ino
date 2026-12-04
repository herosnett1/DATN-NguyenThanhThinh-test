/*
 * Test rieng: kiem tra chieu quay motor cua qua 2 relay
 * KHONG dung MQTT/WiFi - chi test phan cung truoc khi viet firmware day du
 *
 * Cach test:
 *   - Mo Serial Monitor (115200 baud)
 *   - Go "1" + Enter  -> kich Relay-1 (GPIO4) trong 2s roi tu tat
 *   - Go "2" + Enter  -> kich Relay-2 (GPIO5) trong 2s roi tu tat
 *   - Quan sat cua chay huong nao, ghi nho lai de viet firmware chinh xac
 */

#define RELAY1_PIN  4   // GPIO4 -> Relay-1 chan "S"
#define RELAY2_PIN  5   // GPIO5 -> Relay-2 chan "S"

#define RUN_TIME_MS   2000   // thoi gian chay thu moi lan - chinh lai cho dung hanh trinh
#define DEAD_TIME_MS  300    // khoang dung an toan truoc khi doi chieu

void stopMotor() {
  digitalWrite(RELAY1_PIN, LOW);
  digitalWrite(RELAY2_PIN, LOW);
}

void runRelay(int pin, const char* label) {
  stopMotor();
  delay(DEAD_TIME_MS);
  Serial.printf("Kich %s trong %dms...\n", label, RUN_TIME_MS);
  digitalWrite(pin, HIGH);
  delay(RUN_TIME_MS);
  stopMotor();
  Serial.println("Da dung.");
}

void setup() {
  Serial.begin(115200);
  delay(500);
  pinMode(RELAY1_PIN, OUTPUT);
  pinMode(RELAY2_PIN, OUTPUT);
  stopMotor();
  Serial.println("\n=== Test Door Relay ===");
  Serial.println("Go '1' = chay Relay-1, '2' = chay Relay-2, 's' = dung ngay");
}

void loop() {
  if (Serial.available()) {
    char c = Serial.read();
    if (c == '1') runRelay(RELAY1_PIN, "Relay-1 (GPIO4)");
    else if (c == '2') runRelay(RELAY2_PIN, "Relay-2 (GPIO5)");
    else if (c == 's') { stopMotor(); Serial.println("STOP khan cap"); }
  }
}
