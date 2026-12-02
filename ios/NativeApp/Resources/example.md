---
title: Reading the River
license: https://www.apache.org/licenses/LICENSE-2.0
---

# Reading the River

## The gauge

A river gauge records the height of the water every morning. The measurements tell us when melting snow reaches the valley. In the field log, the station is called Côte du Pin.

## Estimating flow

Water speed is written as $v$. The cross-sectional area is written as $A$. Multiplying the two gives the estimated flow:

$$
Q = A v
$$

| Season | Area (m²) | Speed (m/s) |
| :--- | ---: | ---: |
| Winter | 4 | 0.5 |
| Spring | 8 | 1.5 |

```mermaid
graph LR
  A[Mountain snow] --> B[Snowmelt]
  B --> C[River gauge]
```

The gauge rises as snow melts. The spring estimate is twelve cubic metres per second.[^estimate]

[^estimate]: These numbers illustrate the calculation. They are synthetic.
