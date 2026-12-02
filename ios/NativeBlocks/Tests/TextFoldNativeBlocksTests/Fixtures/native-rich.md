# 水位 وقياس النهر

## Reading the gauge

Côte du Pin reports 水位 and قياس النهر. The corrected area is $\frac{a_i}{b^{2}}$ before calibration.

$$
q_j^{2} = \frac{\sqrt{a_i}}{b + 1}
$$

| Gauge | Change | Raw reading |
| --- | --- | --- |
| 林間 | −2.50 | 001 |
| النهر | 04.00 | 007 |

[Open the calibration section](#calibration).

```swift
let source = "水 & < 4"
  let reading = 007
```

```mermaid
flowchart TD
  input("مدخل") -->|sample| check{Check?}
  check --> correct[補正]
  check -.-> input
```

```mermaid
sequenceDiagram
  測定->>記録: 7
```

## Calibration

Use the [field guide](https://example.org/guide?from=river&lang=ja). Record the result.
