## Simple Lending Protocol (Foundry)

A minimal two-asset lending pool:

- Lenders supply the `borrowToken` to provide liquidity.
- Borrowers deposit the `collateralToken` and borrow the `borrowToken`.
- Collateral checks use a price oracle (mock in tests) with fixed parameters:
	- LTV: 75%
	- Liquidation threshold: 80%
	- Liquidation bonus: 5%

Contracts:

- `LendingPool` in `src/LendingPool.sol`
- `MockERC20` and `MockOracle` in `src/mocks/`

## Usage

### Build

```shell
$ forge build
```

### Test

```shell
$ forge test
```

### Format

```shell
$ forge fmt
```

### Gas Snapshots

```shell
$ forge snapshot
```

### Anvil

```shell
$ anvil
```

### Deploy

```shell
$ # no deploy script included; deploy via your preferred workflow
```

### Cast

```shell
$ cast <subcommand>
```

### Help

```shell
$ forge --help
$ anvil --help
$ cast --help
```
