# Telephone gateway: reference logic and simulator

The core of the future gateway, written before any server so that its behaviour is specified and tested first. It is standard-library Python with no dependencies, no network access and no secrets.

| File | Purpose |
| --- | --- |
| `call_machine.py` | Loads `../spec/call-state-machine.json` and applies events to one call. Every event ends in a disposition: `applied`, `duplicate`, `ignored`, `refused`, `anomaly` or `terminal` |
| `simulator.py` | A simulated provider: seventeen scripted call scenarios, and a perturbation function that duplicates, delays and drops events |
| `test_call_machine.py` | Checks the specification, the scripted scenarios, duplicate and late events, and the invariants under randomly perturbed delivery |
| `test_contract.py` | Checks `../../docs/api/openapi.json` and that it agrees with the specification |

Run from the repository root:

```bash
python3 -m unittest discover -s telephony/gateway -v
```

Everything here is **simulated**. It shows that the logic is consistent, not that a telephone provider behaves this way. See [docs/telephony.md](../../docs/telephony.md).
