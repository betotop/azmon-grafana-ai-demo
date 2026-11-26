"""Basic Locust scenario for Azure Load Testing (enableLoadTesting=true).

Run it with scripts/loadtest.sh, or locally:  locust -f loadtest/locustfile.py --host https://<api-url>
"""

import random

from locust import HttpUser, between, task

CUSTOMERS = ["Fabrikam", "Northwind", "Adatum", "Tailspin", "Wingtip", "Litware"]
PRODUCTS = ["laptop", "monitor", "keyboard", "mouse", "headset", "webcam", "dock"]


class ContosoShopper(HttpUser):
    wait_time = between(0.5, 2)

    def on_start(self):
        self.order_ids = []

    @task(5)
    def create_order(self):
        payload = {
            "customer": random.choice(CUSTOMERS),
            "product": random.choice(PRODUCTS),
            "quantity": random.randint(1, 4),
        }
        with self.client.post("/orders", json=payload, name="POST /orders", catch_response=True) as response:
            if response.status_code == 201:
                self.order_ids.append(response.json()["id"])
                self.order_ids = self.order_ids[-50:]
            else:
                response.failure(f"HTTP {response.status_code}")

    @task(3)
    def read_order(self):
        if self.order_ids:
            self.client.get(f"/orders/{random.choice(self.order_ids)}", name="GET /orders/{id}")

    @task(1)
    def recommend(self):
        self.client.get(f"/recommend?product={random.choice(PRODUCTS)}", name="GET /recommend")

    @task(1)
    def list_orders(self):
        self.client.get("/orders?limit=10", name="GET /orders")
