- The mrbbc engine bridge checks `Fiber.current` identity across suspension,
  resumption and GC, including the live root fiber.
