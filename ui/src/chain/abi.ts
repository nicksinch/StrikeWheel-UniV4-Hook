import { parseAbi } from 'viem'

export const strikewheelAbi = parseAbi([
  'function mode() view returns (uint8)',
  'function tickLower() view returns (int24)',
  'function tickUpper() view returns (int24)',
  'function epochExpiry() view returns (uint64)',
  'function idle0() view returns (uint256)',
  'function idle1() view returns (uint256)',
  'function totalSupply() view returns (uint256)',
  'function balanceOf(address) view returns (uint256)',
  'function currentFee() view returns (uint24)',
  'function feeParams() view returns (uint24 baseFee, uint24 minFee, uint24 maxFee, uint24 feePerTick, uint24 maxTickDelta, uint32 halfLife)',
  'function currentVolatilityTicks() view returns (uint256)',
  'function canRoll() view returns (bool)',
  'function canDeposit() view returns (bool)',
  'function positionLiquidity() view returns (uint128)',
  'function previewWithdraw(uint256 shares) view returns (uint256 amount0, uint256 amount1)',
  'function liquidityForAmount(uint256 amount) view returns (uint128)',
  'function previewDeposit(uint128 liquidity) view returns (uint256 shares, uint256 amount0, uint256 amount1)',
  'function poolKey() view returns ((address currency0, address currency1, uint24 fee, int24 tickSpacing, address hooks))',
  'function deposit(uint128 liquidity, uint256 maxAmount1, address to, uint256 deadline) payable returns (uint256 shares, uint256 amount0, uint256 amount1)',
  'function withdraw(uint256 shares, uint256 minAmount0, uint256 minAmount1, address to, uint256 deadline) returns (uint256 amount0, uint256 amount1)',
  'function roll()',
  'event RangePlaced(uint8 indexed mode, int24 tickLower, int24 tickUpper, uint128 liquidity, uint64 epochExpiry)',
  'event Deposit(address indexed payer, address indexed to, uint128 liquidity, uint256 shares, uint256 amount0, uint256 amount1)',
  'event Withdraw(address indexed owner, address indexed to, uint256 shares, uint256 amount0, uint256 amount1)',
  'event Flipped(uint8 indexed newMode, int24 tick)',
  'event Rolled(uint8 indexed mode, int24 tick, int24 refTick)',
  'event VolatilityUpdated(uint256 sampleTicks, uint256 volatility, uint24 fee)',
  'error InvalidParams()',
  'error PoolNotInitialized()',
  'error InvalidRange()',
  'error OnlyHookLiquidity()',
  'error PositionNotSingleSided()',
  'error DepositTooSmall()',
  'error ZeroShares()',
  'error ZeroLiquidity()',
  'error EmptyPosition()',
  'error Slippage()',
  'error Expired()',
  'error Reentrancy()',
  'error NothingToRoll()',
])

export const poolManagerAbi = parseAbi([
  'function extsload(bytes32 slot) view returns (bytes32)',
  'event Swap(bytes32 indexed id, address indexed sender, int128 amount0, int128 amount1, uint160 sqrtPriceX96, uint128 liquidity, int24 tick, uint24 fee)',
])

export const swapRouterAbi = parseAbi([
  'function swap((address currency0, address currency1, uint24 fee, int24 tickSpacing, address hooks) key, (bool zeroForOne, int256 amountSpecified, uint160 sqrtPriceLimitX96) params, (bool takeClaims, bool settleUsingBurn) testSettings, bytes hookData) payable returns (int256 delta)',
])
