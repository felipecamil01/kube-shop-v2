import assert from "node:assert/strict";

const base = "http://frontend:8080";
const get = async (route) => {
  const response = await fetch(base + route, {
    signal: AbortSignal.timeout(10000),
  });
  assert.equal(response.status, 200, route);
  return response.json();
};

const html = await fetch(base, { signal: AbortSignal.timeout(10000) });
assert.equal(html.status, 200);
assert.match(await html.text(), /KubeShop/);
await get("/api/health/ready");

const { products } = await get("/api/products");
assert.equal(products.length, 6);

const before = await get("/api/orders");
let testOrder = before.orders[0];
if (!testOrder) {
  const response = await fetch(base + "/api/orders", {
    method: "POST",
    headers: { "Content-Type": "application/json" },
    body: JSON.stringify({ items: [{ productId: products[0].id, quantity: 1 }] }),
    signal: AbortSignal.timeout(10000),
  });
  assert.equal(response.status, 201);
  testOrder = (await response.json()).order;
}

const after = await get("/api/orders");
assert.ok(after.orders.some((order) => order.id === testOrder.id));
for (const route of ["/api/metrics", "/api/lab/cpu"]) {
  assert.equal((await fetch(base + route)).status, 404);
}

console.log(
  JSON.stringify({
    result: "PASS",
    orderId: testOrder.id,
    checks: "frontend, proxy, readiness, catalog, and persistent order read",
  }),
);
