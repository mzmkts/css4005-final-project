// Spiky traffic (variant traffic_pattern = spiky): idle -> sudden spike -> idle.
//   k6 run -e LB_IP=<ip> loadtest/spike.js
import http from "k6/http";
import { check, sleep } from "k6";

export const options = {
  insecureSkipTLSVerify: true, // self-signed certificate on the LB (ADR-005)
  stages: [
    { duration: "1m", target: 5 },    // baseline
    { duration: "20s", target: 150 }, // SPIKE
    { duration: "4m", target: 150 },  // sustained peak: HPA (50% CPU) + node autoscaler react
    { duration: "20s", target: 5 },   // spike ends
    { duration: "8m", target: 5 },    // scale-in (HPA window 5 min, MIG window 5 min)
  ],
  thresholds: { http_req_failed: ["rate<0.02"], http_req_duration: ["p(95)<1000"] },
};

const base = `https://${__ENV.LB_IP}`;

export default function () {
  const r = http.get(`${base}/api/items?limit=20`);
  check(r, { "status 200": (x) => x.status === 200 });
  if (Math.random() < 0.2) {
    http.post(`${base}/api/items`, JSON.stringify({ title: "feedback", description: "load test" }), {
      headers: { "content-type": "application/json" },
    });
  }
  sleep(0.2);
}
