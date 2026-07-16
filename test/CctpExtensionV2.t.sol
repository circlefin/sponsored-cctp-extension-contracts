// SPDX-License-Identifier: Apache-2.0
pragma solidity 0.8.28;

import {Test} from "forge-std/Test.sol";
import {CctpExtensionV2} from "../src/CctpExtensionV2.sol";
import {ICctpExtensionV2} from "../src/interfaces/ICctpExtensionV2.sol";
import {IFeeManager} from "../src/interfaces/IFeeManager.sol";
import {ITokenMessengerV2} from "../src/interfaces/ITokenMessengerV2.sol";
import {Pausing} from "../src/modules/Pausing.sol";
import {Rescuable} from "../src/modules/Rescuable.sol";
import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

/// @dev Mock EIP-3009 token that tracks allowances and supports
///      receiveWithAuthorization. Extends a minimal ERC20 for allowance
///      tracking used by SafeERC20.
contract MockEIP3009Token is Test {
    string public name = "MockUSDC";
    string public symbol = "USDC";
    uint8 public decimals = 6;

    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;
    mapping(address => mapping(bytes32 => bool)) public authorizationState;
    uint256 public totalSupply;

    bool public shouldRevertAuth;

    event Transfer(address indexed from, address indexed to, uint256 value);
    event Approval(address indexed owner, address indexed spender, uint256 value);

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
        totalSupply += amount;
        emit Transfer(address(0), to, amount);
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        emit Transfer(msg.sender, to, amount);
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        if (allowance[from][msg.sender] != type(uint256).max) {
            allowance[from][msg.sender] -= amount;
        }
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        emit Transfer(from, to, amount);
        return true;
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        emit Approval(msg.sender, spender, amount);
        return true;
    }

    function setShouldRevertAuth(bool _shouldRevert) external {
        shouldRevertAuth = _shouldRevert;
    }

    function setAuthorizationState(address authorizer, bytes32 nonce, bool consumed) external {
        authorizationState[authorizer][nonce] = consumed;
    }

    /// @dev Mock receiveWithAuthorization. Moves tokens from `from` to `to`
    ///      without checking real signatures. Reverts if shouldRevertAuth is
    ///      set (simulates non-front-runnable failures like expired auth).
    ///      Marks the nonce as consumed on success.
    function receiveWithAuthorization(
        address from,
        address to,
        uint256 value,
        uint256, // validAfter
        uint256, // validBefore
        bytes32 nonce,
        uint8, // v
        bytes32, // r
        bytes32 // s
    ) external {
        require(!shouldRevertAuth, "Authorization failed");
        require(to == msg.sender, "Caller must be the payee");
        balanceOf[from] -= value;
        balanceOf[to] += value;
        authorizationState[from][nonce] = true;
        emit Transfer(from, to, value);
    }
}

contract CctpExtensionV2Test is Test {
    MockEIP3009Token public mockToken;
    CctpExtensionV2 public extension;

    address public owner = makeAddr("owner");
    address public pauser = makeAddr("pauser");
    address public rescuer = makeAddr("rescuer");
    address public tokenMessengerAddr = makeAddr("tokenMessenger");
    address public depositor = makeAddr("depositor");
    address public caller = makeAddr("caller");

    // ========================= Events =========================

    event SponsoredDepositForBurn(
        bytes32 indexed authNonce,
        address indexed depositor,
        bytes32 mintRecipient,
        uint32 destinationDomain,
        uint256 burnAmount
    );

    event SponsoredDepositForBurnSkipped(bytes32 indexed authNonce, address indexed depositor);

    event TokenMessengerWithFeesUpdated(address indexed oldAddress, address indexed newAddress);

    event RescuerChanged(address indexed oldRescuer, address indexed newRescuer);

    event OwnershipTransferred(address indexed previousOwner, address indexed newOwner);

    event Initialized(uint64 version);

    event PauserChanged(address indexed oldPauser, address indexed newPauser);

    // ========================= Setup =========================

    function setUp() public {
        mockToken = new MockEIP3009Token();
        extension = _deployProxy(
            CctpExtensionV2.InitParams({
                owner: owner,
                pauser: pauser,
                rescuer: rescuer,
                tokenMessenger: tokenMessengerAddr,
                token: address(mockToken),
                tokenMessengerWithFees: address(0)
            })
        );
    }

    // ========================= Helpers =========================

    // CCTP domain IDs (from circlefin/evm-cctp-contracts FinalityThresholds.sol)
    uint32 internal constant DOMAIN_ARBITRUM = 3;
    uint32 internal constant DOMAIN_HYPEREVM = 19;

    // CCTP finality thresholds
    // CCTP finality thresholds: 1000 = fast transfer, 2000 = standard
    uint32 internal constant FINALITY_FAST_TRANSFER = 1000;

    // Test max fee: must be less than smallest depositData.amount in tests
    uint256 internal constant MAX_FEE = 10;

    // Realistic test addresses
    address internal mintRecipientRaw = makeAddr("mintRecipient");
    address internal destinationCallerRaw = makeAddr("destinationCaller");

    function _buildDepositData(uint256 amount, bytes memory hookData)
        internal
        view
        returns (ICctpExtensionV2.SponsoredDepositForBurnData memory)
    {
        return ICctpExtensionV2.SponsoredDepositForBurnData({
            amount: amount,
            destinationDomain: DOMAIN_HYPEREVM,
            mintRecipient: bytes32(uint256(uint160(mintRecipientRaw))),
            destinationCaller: bytes32(uint256(uint160(destinationCallerRaw))),
            maxFee: MAX_FEE,
            minFinalityThreshold: FINALITY_FAST_TRANSFER,
            hookData: hookData
        });
    }

    function _buildQuotedDepositData(uint256 amount, bytes memory hookData, bytes memory signedQuote)
        internal
        view
        returns (ICctpExtensionV2.SponsoredQuotedDepositForBurnData memory)
    {
        return ICctpExtensionV2.SponsoredQuotedDepositForBurnData({
            amount: amount,
            destinationDomain: DOMAIN_HYPEREVM,
            mintRecipient: bytes32(uint256(uint160(mintRecipientRaw))),
            destinationCaller: bytes32(uint256(uint160(destinationCallerRaw))),
            signedQuote: signedQuote,
            hookData: hookData
        });
    }

    function _deriveAuthNonce(
        address from,
        uint256 amount,
        uint256 authValidAfter,
        uint256 authValidBefore,
        ICctpExtensionV2.SponsoredDepositForBurnData memory depositData
    ) internal pure returns (bytes32) {
        return keccak256(abi.encode(from, amount, authValidAfter, authValidBefore, depositData));
    }

    function _deriveQuotedAuthNonce(
        address from,
        uint256 amount,
        uint256 authValidAfter,
        uint256 authValidBefore,
        ICctpExtensionV2.SponsoredQuotedDepositForBurnData memory depositData
    ) internal pure returns (bytes32) {
        return keccak256(abi.encode(from, amount, authValidAfter, authValidBefore, depositData));
    }

    function _buildAuthData(address from, uint256 amount, bytes32 authNonce)
        internal
        pure
        returns (ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom memory)
    {
        return ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom({
            from: from,
            amount: amount,
            authValidAfter: 0,
            authValidBefore: type(uint256).max,
            authNonce: authNonce,
            v: 27,
            r: bytes32(uint256(0x1)),
            s: bytes32(uint256(0x2))
        });
    }

    /// @dev Builds both deposit data and matching auth data.
    function _buildMatchingPair(address from, uint256 amount, bytes memory hookData)
        internal
        view
        returns (
            ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom memory authData,
            ICctpExtensionV2.SponsoredDepositForBurnData memory depositData
        )
    {
        depositData = _buildDepositData(amount, hookData);
        bytes32 authNonce = _deriveAuthNonce(from, amount, 0, type(uint256).max, depositData);
        authData = _buildAuthData(from, amount, authNonce);
    }

    /// @dev Builds deposit data and matching auth data for batching.
    ///      authAmount = total pulled, depositAmount = per-burn amount.
    function _buildMatchingPairBatched(address from, uint256 authAmount, uint256 depositAmount, bytes memory hookData)
        internal
        view
        returns (
            ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom memory authData,
            ICctpExtensionV2.SponsoredDepositForBurnData memory depositData
        )
    {
        depositData = _buildDepositData(depositAmount, hookData);
        bytes32 authNonce = _deriveAuthNonce(from, authAmount, 0, type(uint256).max, depositData);
        authData = _buildAuthData(from, authAmount, authNonce);
    }

    /// @dev Deploys CctpExtensionV2 behind an ERC1967 proxy and initializes it.
    function _deployProxy(CctpExtensionV2.InitParams memory params) internal returns (CctpExtensionV2) {
        CctpExtensionV2 impl = new CctpExtensionV2();
        bytes memory initData = abi.encodeCall(CctpExtensionV2.initialize, params);
        ERC1967Proxy proxy = new ERC1967Proxy(address(impl), initData);
        return CctpExtensionV2(address(proxy));
    }

    /// @dev Deploys CctpExtensionV2 behind a proxy expecting the initialize to revert.
    function _deployProxyExpectRevert(CctpExtensionV2.InitParams memory params) internal returns (CctpExtensionV2) {
        CctpExtensionV2 impl = new CctpExtensionV2();
        bytes memory initData = abi.encodeCall(CctpExtensionV2.initialize, params);
        // Deploy proxy — this will call initialize which should revert
        new ERC1967Proxy(address(impl), initData);
        // Won't reach here
        return CctpExtensionV2(address(0));
    }

    function _mockDepositForBurnSuccess() internal {
        vm.mockCall(
            tokenMessengerAddr,
            abi.encodeWithSignature("depositForBurn(uint256,uint32,bytes32,address,bytes32,uint256,uint32)"),
            abi.encode()
        );
    }

    function _mockDepositForBurnWithHookSuccess() internal {
        vm.mockCall(
            tokenMessengerAddr,
            abi.encodeWithSignature(
                "depositForBurnWithHook(uint256,uint32,bytes32,address,bytes32,uint256,uint32,bytes)"
            ),
            abi.encode()
        );
    }

    /// @dev Sets up mocks for fee-quoted path validation: feeManager() getter
    ///      and decodeQuote() returning a quote with FORWARD + PRE_FINALITY items.
    ///      The contract now decodes the quote once and sums only FORWARD/PRE_FINALITY
    ///      items itself (no getQuoteTotal call).
    /// @dev Mock fee service validation. When hasForward is true, the mock quote
    ///      includes a FORWARD item (requires non-empty hookData). When false,
    ///      only PRE_FINALITY items are used (empty hookData is acceptable).
    function _mockFeeServiceValidation(address feeService, uint256 totalFee, uint256 quoteNonce, bool hasForward)
        internal
    {
        address mockFeeManager = makeAddr("feeManager");

        // Mock feeManager() on the fee service
        vm.mockCall(feeService, abi.encodeWithSignature("feeManager()"), abi.encode(mockFeeManager));

        // Build quote items that sum to totalFee
        IFeeManager.QuoteItem[] memory items;
        if (totalFee > 0 && hasForward) {
            items = new IFeeManager.QuoteItem[](2);
            uint256 forwardFee = totalFee / 2;
            uint256 preFinalityFee = totalFee - forwardFee;
            items[0] = IFeeManager.QuoteItem("FORWARD", bytes32(0), forwardFee);
            items[1] = IFeeManager.QuoteItem("PRE_FINALITY", bytes32(0), preFinalityFee);
        } else if (totalFee > 0) {
            items = new IFeeManager.QuoteItem[](1);
            items[0] = IFeeManager.QuoteItem("PRE_FINALITY", bytes32(0), totalFee);
        } else {
            items = new IFeeManager.QuoteItem[](0);
        }

        IFeeManager.Quote memory quote =
            IFeeManager.Quote({items: items, expiry: 0, feeToken: address(mockToken), nonce: quoteNonce, signature: ""});
        vm.mockCall(mockFeeManager, abi.encodeWithSignature("decodeQuote(bytes)"), abi.encode(quote));

        // Mock the decoded-quote overload of getQuoteTotal (used after decodeQuote)
        vm.mockCall(
            mockFeeManager,
            abi.encodeWithSignature("getQuoteTotal(((string,bytes32,uint256)[],uint256,address,uint256,bytes))"),
            abi.encode(totalFee, address(mockToken))
        );
    }

    /// @dev Convenience overload: defaults to no FORWARD items (safe with empty hookData).
    function _mockFeeServiceValidation(address feeService, uint256 totalFee, uint256 quoteNonce) internal {
        _mockFeeServiceValidation(feeService, totalFee, quoteNonce, false);
    }

    // ========================= Initialize Tests =========================

    function test_initialize_setsStateVariablesCorrectly() public view {
        assertEq(extension.owner(), owner);
        assertEq(extension.rescuer(), rescuer);
        assertEq(extension.tokenMessenger(), tokenMessengerAddr);
        assertEq(extension.token(), address(mockToken));
        assertEq(extension.tokenMessengerWithFees(), address(0));
    }

    function test_initialize_grantsAllowanceToTokenMessenger() public view {
        assertEq(mockToken.allowance(address(extension), tokenMessengerAddr), type(uint256).max);
    }

    function test_initialize_revertsIfOwnerIsZeroAddress() public {
        CctpExtensionV2 impl = new CctpExtensionV2();
        vm.expectRevert(abi.encodeWithSelector(CctpExtensionV2.InvalidAddress.selector, "owner"));
        new ERC1967Proxy(
            address(impl),
            abi.encodeCall(
                CctpExtensionV2.initialize,
                CctpExtensionV2.InitParams({
                    owner: address(0),
                    pauser: pauser,
                    rescuer: rescuer,
                    tokenMessenger: tokenMessengerAddr,
                    token: address(mockToken),
                    tokenMessengerWithFees: address(0)
                })
            )
        );
    }

    function test_initialize_revertsIfRescuerIsZeroAddress() public {
        CctpExtensionV2 impl = new CctpExtensionV2();
        vm.expectRevert(abi.encodeWithSelector(CctpExtensionV2.InvalidAddress.selector, "rescuer"));
        new ERC1967Proxy(
            address(impl),
            abi.encodeCall(
                CctpExtensionV2.initialize,
                CctpExtensionV2.InitParams({
                    owner: owner,
                    pauser: pauser,
                    rescuer: address(0),
                    tokenMessenger: tokenMessengerAddr,
                    token: address(mockToken),
                    tokenMessengerWithFees: address(0)
                })
            )
        );
    }

    function test_initialize_revertsIfTokenMessengerIsZeroAddress() public {
        CctpExtensionV2 impl = new CctpExtensionV2();
        vm.expectRevert(abi.encodeWithSelector(CctpExtensionV2.InvalidAddress.selector, "tokenMessenger"));
        new ERC1967Proxy(
            address(impl),
            abi.encodeCall(
                CctpExtensionV2.initialize,
                CctpExtensionV2.InitParams({
                    owner: owner,
                    pauser: pauser,
                    rescuer: rescuer,
                    tokenMessenger: address(0),
                    token: address(mockToken),
                    tokenMessengerWithFees: address(0)
                })
            )
        );
    }

    function test_initialize_revertsIfTokenIsZeroAddress() public {
        CctpExtensionV2 impl = new CctpExtensionV2();
        vm.expectRevert(abi.encodeWithSelector(CctpExtensionV2.InvalidAddress.selector, "token"));
        new ERC1967Proxy(
            address(impl),
            abi.encodeCall(
                CctpExtensionV2.initialize,
                CctpExtensionV2.InitParams({
                    owner: owner,
                    pauser: pauser,
                    rescuer: rescuer,
                    tokenMessenger: tokenMessengerAddr,
                    token: address(0),
                    tokenMessengerWithFees: address(0)
                })
            )
        );
    }

    function test_initialize_revertsIfCalledTwice() public {
        vm.expectRevert(bytes4(0xf92ee8a9)); // InvalidInitialization() selector
        extension.initialize(
            CctpExtensionV2.InitParams({
                owner: owner,
                pauser: pauser,
                rescuer: rescuer,
                tokenMessenger: tokenMessengerAddr,
                token: address(mockToken),
                tokenMessengerWithFees: address(0)
            })
        );
    }

    function test_initialize_emitsOwnershipTransferredEvent() public {
        CctpExtensionV2 impl = new CctpExtensionV2();
        address predictedProxy = vm.computeCreateAddress(address(this), vm.getNonce(address(this)));
        vm.expectEmit(true, true, true, true, predictedProxy);
        emit OwnershipTransferred(address(0), owner);
        new ERC1967Proxy(
            address(impl),
            abi.encodeCall(
                CctpExtensionV2.initialize,
                CctpExtensionV2.InitParams({
                    owner: owner,
                    pauser: pauser,
                    rescuer: rescuer,
                    tokenMessenger: tokenMessengerAddr,
                    token: address(mockToken),
                    tokenMessengerWithFees: address(0)
                })
            )
        );
    }

    function test_initialize_emitsRescuerChangedEvent() public {
        CctpExtensionV2 impl = new CctpExtensionV2();
        address predictedProxy = vm.computeCreateAddress(address(this), vm.getNonce(address(this)));
        vm.expectEmit(true, true, true, true, predictedProxy);
        emit RescuerChanged(address(0), rescuer);
        new ERC1967Proxy(
            address(impl),
            abi.encodeCall(
                CctpExtensionV2.initialize,
                CctpExtensionV2.InitParams({
                    owner: owner,
                    pauser: pauser,
                    rescuer: rescuer,
                    tokenMessenger: tokenMessengerAddr,
                    token: address(mockToken),
                    tokenMessengerWithFees: address(0)
                })
            )
        );
    }

    function test_initialize_emitsInitializedEvent() public {
        CctpExtensionV2 impl = new CctpExtensionV2();
        address predictedProxy = vm.computeCreateAddress(address(this), vm.getNonce(address(this)));
        vm.expectEmit(true, true, true, true, predictedProxy);
        emit Initialized(1);
        new ERC1967Proxy(
            address(impl),
            abi.encodeCall(
                CctpExtensionV2.initialize,
                CctpExtensionV2.InitParams({
                    owner: owner,
                    pauser: pauser,
                    rescuer: rescuer,
                    tokenMessenger: tokenMessengerAddr,
                    token: address(mockToken),
                    tokenMessengerWithFees: address(0)
                })
            )
        );
    }

    function test_initialize_grantsAllowanceToFeeServiceIfProvided() public {
        address feeService = makeAddr("feeService");
        CctpExtensionV2 ext = _deployProxy(
            CctpExtensionV2.InitParams({
                owner: owner,
                pauser: pauser,
                rescuer: rescuer,
                tokenMessenger: tokenMessengerAddr,
                token: address(mockToken),
                tokenMessengerWithFees: feeService
            })
        );
        assertEq(mockToken.allowance(address(ext), feeService), type(uint256).max);
    }

    // ========================= setTokenMessengerWithFees Tests =========================

    function test_setTokenMessengerWithFees_setsAddress() public {
        address newTmwf = makeAddr("newFeeService");
        vm.prank(owner);
        extension.setTokenMessengerWithFees(newTmwf);
        assertEq(extension.tokenMessengerWithFees(), newTmwf);
    }

    function test_setTokenMessengerWithFees_grantsAllowance() public {
        address newTmwf = makeAddr("newFeeService");
        vm.prank(owner);
        extension.setTokenMessengerWithFees(newTmwf);
        assertEq(mockToken.allowance(address(extension), newTmwf), type(uint256).max);
    }

    function test_setTokenMessengerWithFees_revokesOldAllowance() public {
        address oldTmwf = makeAddr("oldFeeService");
        address newTmwf = makeAddr("newFeeService");

        vm.prank(owner);
        extension.setTokenMessengerWithFees(oldTmwf);
        assertEq(mockToken.allowance(address(extension), oldTmwf), type(uint256).max);

        vm.prank(owner);
        extension.setTokenMessengerWithFees(newTmwf);
        assertEq(mockToken.allowance(address(extension), oldTmwf), 0);
        assertEq(mockToken.allowance(address(extension), newTmwf), type(uint256).max);
    }

    function test_setTokenMessengerWithFees_emitsEvent() public {
        address newTmwf = makeAddr("newFeeService");
        vm.expectEmit(true, true, true, true, address(extension));
        emit TokenMessengerWithFeesUpdated(address(0), newTmwf);
        vm.prank(owner);
        extension.setTokenMessengerWithFees(newTmwf);
    }

    function test_setTokenMessengerWithFees_revertsIfNotOwner() public {
        vm.prank(caller);
        vm.expectRevert();
        extension.setTokenMessengerWithFees(makeAddr("newFeeService"));
    }

    function test_setTokenMessengerWithFees_revertsIfUnchanged() public {
        address feeService = makeAddr("feeService");

        vm.prank(owner);
        extension.setTokenMessengerWithFees(feeService);

        vm.prank(owner);
        vm.expectRevert(CctpExtensionV2.TokenMessengerWithFeesUnchanged.selector);
        extension.setTokenMessengerWithFees(feeService);
    }

    function test_setTokenMessengerWithFees_disablesModeBWhenSetToZero() public {
        address feeService = makeAddr("feeService");
        // Enable
        vm.prank(owner);
        extension.setTokenMessengerWithFees(feeService);
        assertEq(extension.tokenMessengerWithFees(), feeService);

        // Disable
        vm.prank(owner);
        extension.setTokenMessengerWithFees(address(0));
        assertEq(extension.tokenMessengerWithFees(), address(0));
        // Old allowance revoked
        assertEq(mockToken.allowance(address(extension), feeService), 0);
    }

    // ========================= batchSponsorDepositForBurn: Happy Path =========================

    function test_batchSponsorDepositForBurn_singleEntry_succeeds() public {
        (
            ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom memory auth,
            ICctpExtensionV2.SponsoredDepositForBurnData memory dep
        ) = _buildMatchingPair(depositor, 1000, new bytes(0));

        mockToken.mint(depositor, 1000);
        _mockDepositForBurnSuccess();

        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[] memory authArr =
            new ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[](1);
        authArr[0] = auth;
        ICctpExtensionV2.SponsoredDepositForBurnData[] memory depositArr =
            new ICctpExtensionV2.SponsoredDepositForBurnData[](1);
        depositArr[0] = dep;

        vm.expectEmit(true, true, true, true, address(extension));
        emit SponsoredDepositForBurn(auth.authNonce, depositor, dep.mintRecipient, dep.destinationDomain, 1000);

        vm.prank(caller);
        extension.batchSponsorDepositForBurn(authArr, depositArr);

        // Verify depositor's tokens were pulled by receiveWithAuthorization
        assertEq(mockToken.balanceOf(depositor), 0);
        // Note: contract balance is non-zero here because vm.mockCall on
        // depositForBurn doesn't execute the real token transfer. In
        // production, TokenMessengerV2 would pull tokens via transferFrom.
    }

    function test_batchSponsorDepositForBurn_verifiesCorrectParamsPassedToTokenMessenger() public {
        (
            ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom memory auth,
            ICctpExtensionV2.SponsoredDepositForBurnData memory dep
        ) = _buildMatchingPair(depositor, 1000, new bytes(0));

        mockToken.mint(depositor, 1000);
        _mockDepositForBurnSuccess();

        // Verify the exact call to TokenMessengerV2
        vm.expectCall(
            tokenMessengerAddr,
            abi.encodeCall(
                ITokenMessengerV2.depositForBurn,
                (
                    dep.amount,
                    dep.destinationDomain,
                    dep.mintRecipient,
                    address(mockToken),
                    dep.destinationCaller,
                    dep.maxFee,
                    dep.minFinalityThreshold
                )
            )
        );

        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[] memory authArr =
            new ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[](1);
        authArr[0] = auth;
        ICctpExtensionV2.SponsoredDepositForBurnData[] memory depositArr =
            new ICctpExtensionV2.SponsoredDepositForBurnData[](1);
        depositArr[0] = dep;

        vm.prank(caller);
        extension.batchSponsorDepositForBurn(authArr, depositArr);
    }

    function test_batchSponsorDepositForBurn_singleEntry_withHookData_succeeds() public {
        bytes memory hookData = abi.encode("test hook data", 12345);
        (
            ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom memory auth,
            ICctpExtensionV2.SponsoredDepositForBurnData memory dep
        ) = _buildMatchingPair(depositor, 1000, hookData);

        mockToken.mint(depositor, 1000);
        _mockDepositForBurnWithHookSuccess();

        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[] memory authArr =
            new ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[](1);
        authArr[0] = auth;
        ICctpExtensionV2.SponsoredDepositForBurnData[] memory depositArr =
            new ICctpExtensionV2.SponsoredDepositForBurnData[](1);
        depositArr[0] = dep;

        vm.expectEmit(true, true, true, true, address(extension));
        emit SponsoredDepositForBurn(auth.authNonce, depositor, dep.mintRecipient, dep.destinationDomain, 1000);

        vm.prank(caller);
        extension.batchSponsorDepositForBurn(authArr, depositArr);
    }

    function test_batchSponsorDepositForBurn_multipleEntries_succeeds() public {
        address depositor2 = makeAddr("depositor2");

        (
            ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom memory auth1,
            ICctpExtensionV2.SponsoredDepositForBurnData memory dep1
        ) = _buildMatchingPair(depositor, 1000, new bytes(0));
        (
            ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom memory auth2,
            ICctpExtensionV2.SponsoredDepositForBurnData memory dep2
        ) = _buildMatchingPair(depositor2, 2000, new bytes(0));

        mockToken.mint(depositor, 1000);
        mockToken.mint(depositor2, 2000);
        _mockDepositForBurnSuccess();

        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[] memory authArr =
            new ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[](2);
        authArr[0] = auth1;
        authArr[1] = auth2;
        ICctpExtensionV2.SponsoredDepositForBurnData[] memory depositArr =
            new ICctpExtensionV2.SponsoredDepositForBurnData[](2);
        depositArr[0] = dep1;
        depositArr[1] = dep2;

        vm.expectEmit(true, true, true, true, address(extension));
        emit SponsoredDepositForBurn(auth1.authNonce, depositor, dep1.mintRecipient, dep1.destinationDomain, 1000);
        vm.expectEmit(true, true, true, true, address(extension));
        emit SponsoredDepositForBurn(auth2.authNonce, depositor2, dep2.mintRecipient, dep2.destinationDomain, 2000);

        vm.prank(caller);
        extension.batchSponsorDepositForBurn(authArr, depositArr);

        // Both depositors' tokens pulled
        assertEq(mockToken.balanceOf(depositor), 0);
        assertEq(mockToken.balanceOf(depositor2), 0);
    }

    // ========================= Idempotency Tests =========================

    function test_batchSponsorDepositForBurn_skipsAlreadyConsumedAuth() public {
        (
            ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom memory auth,
            ICctpExtensionV2.SponsoredDepositForBurnData memory dep
        ) = _buildMatchingPair(depositor, 1000, new bytes(0));

        mockToken.mint(depositor, 1000);
        // Mark nonce as consumed
        mockToken.setAuthorizationState(depositor, auth.authNonce, true);

        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[] memory authArr =
            new ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[](1);
        authArr[0] = auth;
        ICctpExtensionV2.SponsoredDepositForBurnData[] memory depositArr =
            new ICctpExtensionV2.SponsoredDepositForBurnData[](1);
        depositArr[0] = dep;

        vm.expectEmit(true, true, true, true, address(extension));
        emit SponsoredDepositForBurnSkipped(auth.authNonce, depositor);

        vm.prank(caller);
        extension.batchSponsorDepositForBurn(authArr, depositArr);

        // Balance unchanged — tokens not pulled
        assertEq(mockToken.balanceOf(depositor), 1000);
    }

    function test_batchSponsorDepositForBurn_mixOfSuccessAndSkip() public {
        address depositor2 = makeAddr("depositor2");

        (
            ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom memory auth1,
            ICctpExtensionV2.SponsoredDepositForBurnData memory dep1
        ) = _buildMatchingPair(depositor, 1000, new bytes(0));
        (
            ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom memory auth2,
            ICctpExtensionV2.SponsoredDepositForBurnData memory dep2
        ) = _buildMatchingPair(depositor2, 2000, new bytes(0));

        // First entry: mark nonce as consumed
        mockToken.mint(depositor, 1000);
        mockToken.setAuthorizationState(depositor, auth1.authNonce, true);

        // Second entry succeeds
        mockToken.mint(depositor2, 2000);
        _mockDepositForBurnSuccess();

        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[] memory authArr =
            new ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[](2);
        authArr[0] = auth1;
        authArr[1] = auth2;
        ICctpExtensionV2.SponsoredDepositForBurnData[] memory depositArr =
            new ICctpExtensionV2.SponsoredDepositForBurnData[](2);
        depositArr[0] = dep1;
        depositArr[1] = dep2;

        vm.expectEmit(true, true, true, true, address(extension));
        emit SponsoredDepositForBurnSkipped(auth1.authNonce, depositor);
        vm.expectEmit(true, true, true, true, address(extension));
        emit SponsoredDepositForBurn(auth2.authNonce, depositor2, dep2.mintRecipient, dep2.destinationDomain, 2000);

        vm.prank(caller);
        extension.batchSponsorDepositForBurn(authArr, depositArr);

        // First depositor skipped — balance unchanged
        assertEq(mockToken.balanceOf(depositor), 1000);
        // Second depositor processed — tokens pulled
        assertEq(mockToken.balanceOf(depositor2), 0);
    }

    function test_batchSponsorDepositForBurn_entireBatchResubmission_allSkipped() public {
        address depositor2 = makeAddr("depositor2");

        (
            ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom memory auth1,
            ICctpExtensionV2.SponsoredDepositForBurnData memory dep1
        ) = _buildMatchingPair(depositor, 1000, new bytes(0));
        (
            ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom memory auth2,
            ICctpExtensionV2.SponsoredDepositForBurnData memory dep2
        ) = _buildMatchingPair(depositor2, 2000, new bytes(0));

        // Mark both nonces as consumed
        mockToken.setAuthorizationState(depositor, auth1.authNonce, true);
        mockToken.setAuthorizationState(depositor2, auth2.authNonce, true);

        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[] memory authArr =
            new ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[](2);
        authArr[0] = auth1;
        authArr[1] = auth2;
        ICctpExtensionV2.SponsoredDepositForBurnData[] memory depositArr =
            new ICctpExtensionV2.SponsoredDepositForBurnData[](2);
        depositArr[0] = dep1;
        depositArr[1] = dep2;

        // Both should be skipped, no reverts
        vm.expectEmit(true, true, true, true, address(extension));
        emit SponsoredDepositForBurnSkipped(auth1.authNonce, depositor);
        vm.expectEmit(true, true, true, true, address(extension));
        emit SponsoredDepositForBurnSkipped(auth2.authNonce, depositor2);

        vm.prank(caller);
        extension.batchSponsorDepositForBurn(authArr, depositArr);
    }

    // ========================= Validation Failure Tests =========================

    function test_batchSponsorDepositForBurn_revertsWhenBatchEmpty() public {
        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[] memory authArr =
            new ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[](0);
        ICctpExtensionV2.SponsoredDepositForBurnData[] memory depositArr =
            new ICctpExtensionV2.SponsoredDepositForBurnData[](0);

        vm.prank(caller);
        vm.expectRevert(CctpExtensionV2.EmptyBatch.selector);
        extension.batchSponsorDepositForBurn(authArr, depositArr);
    }

    function test_batchSponsorDepositForBurn_revertsWhenArrayLengthMismatch() public {
        (
            ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom memory auth1,
            ICctpExtensionV2.SponsoredDepositForBurnData memory dep1
        ) = _buildMatchingPair(depositor, 1000, new bytes(0));
        (ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom memory auth2,) =
            _buildMatchingPair(depositor, 2000, new bytes(0));

        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[] memory authArr =
            new ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[](2);
        authArr[0] = auth1;
        authArr[1] = auth2;
        ICctpExtensionV2.SponsoredDepositForBurnData[] memory depositArr =
            new ICctpExtensionV2.SponsoredDepositForBurnData[](1);
        depositArr[0] = dep1;

        vm.prank(caller);
        vm.expectRevert(CctpExtensionV2.ArrayLengthMismatch.selector);
        extension.batchSponsorDepositForBurn(authArr, depositArr);
    }

    function test_batchSponsorDepositForBurn_revertsWhenAmountIsZero() public {
        (
            ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom memory auth,
            ICctpExtensionV2.SponsoredDepositForBurnData memory dep
        ) = _buildMatchingPair(depositor, 0, new bytes(0));

        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[] memory authArr =
            new ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[](1);
        authArr[0] = auth;
        ICctpExtensionV2.SponsoredDepositForBurnData[] memory depositArr =
            new ICctpExtensionV2.SponsoredDepositForBurnData[](1);
        depositArr[0] = dep;

        vm.prank(caller);
        vm.expectRevert(CctpExtensionV2.ZeroAmount.selector);
        extension.batchSponsorDepositForBurn(authArr, depositArr);
    }

    function test_batchSponsorDepositForBurn_revertsOnAuthNonceMismatch() public {
        ICctpExtensionV2.SponsoredDepositForBurnData memory dep = _buildDepositData(1000, new bytes(0));

        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[] memory authArr =
            new ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[](1);
        authArr[0] = _buildAuthData(depositor, 1000, bytes32(uint256(0xDEAD)));
        ICctpExtensionV2.SponsoredDepositForBurnData[] memory depositArr =
            new ICctpExtensionV2.SponsoredDepositForBurnData[](1);
        depositArr[0] = dep;

        vm.prank(caller);
        vm.expectRevert(CctpExtensionV2.AuthNonceMismatch.selector);
        extension.batchSponsorDepositForBurn(authArr, depositArr);
    }

    // ========================= Nonce Binding Security Tests =========================

    function test_batchSponsorDepositForBurn_nonceBindingPreventsTampering() public {
        // Build correct pair
        (ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom memory auth,) =
            _buildMatchingPair(depositor, 1000, new bytes(0));

        // Tampered deposit data (different destination)
        ICctpExtensionV2.SponsoredDepositForBurnData memory tamperedDeposit = _buildDepositData(1000, new bytes(0));
        tamperedDeposit.destinationDomain = DOMAIN_ARBITRUM; // tamper: HyperEVM -> Arbitrum

        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[] memory authArr =
            new ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[](1);
        authArr[0] = auth;
        ICctpExtensionV2.SponsoredDepositForBurnData[] memory depositArr =
            new ICctpExtensionV2.SponsoredDepositForBurnData[](1);
        depositArr[0] = tamperedDeposit;

        vm.prank(caller);
        vm.expectRevert(CctpExtensionV2.AuthNonceMismatch.selector);
        extension.batchSponsorDepositForBurn(authArr, depositArr);
    }

    function test_batchSponsorDepositForBurn_nonceBindingPreventsMintRecipientTampering() public {
        (ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom memory auth,) =
            _buildMatchingPair(depositor, 1000, new bytes(0));

        ICctpExtensionV2.SponsoredDepositForBurnData memory tamperedDeposit = _buildDepositData(1000, new bytes(0));
        tamperedDeposit.mintRecipient = bytes32(uint256(0xBAD));

        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[] memory authArr =
            new ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[](1);
        authArr[0] = auth;
        ICctpExtensionV2.SponsoredDepositForBurnData[] memory depositArr =
            new ICctpExtensionV2.SponsoredDepositForBurnData[](1);
        depositArr[0] = tamperedDeposit;

        vm.prank(caller);
        vm.expectRevert(CctpExtensionV2.AuthNonceMismatch.selector);
        extension.batchSponsorDepositForBurn(authArr, depositArr);
    }

    // ========================= Mode B Gating Tests =========================

    function test_batchSponsorQuotedDepositForBurn_revertsWhenFeeServiceNotConfigured() public {
        // Build deposit with signedQuote (Mode B) but fee service is address(0)
        ICctpExtensionV2.SponsoredQuotedDepositForBurnData memory dep =
            _buildQuotedDepositData(1000, new bytes(0), abi.encode("signed quote"));
        bytes32 authNonce = _deriveQuotedAuthNonce(depositor, 1000, 0, type(uint256).max, dep);
        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom memory auth = _buildAuthData(depositor, 1000, authNonce);

        mockToken.mint(depositor, 1000);

        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[] memory authArr =
            new ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[](1);
        authArr[0] = auth;
        ICctpExtensionV2.SponsoredQuotedDepositForBurnData[] memory depositArr =
            new ICctpExtensionV2.SponsoredQuotedDepositForBurnData[](1);
        depositArr[0] = dep;

        vm.prank(caller);
        vm.expectRevert(CctpExtensionV2.TokenMessengerWithFeesNotConfigured.selector);
        extension.batchSponsorQuotedDepositForBurn(authArr, depositArr);
    }

    function test_batchSponsorQuotedDepositForBurn_routesToFeeServiceWhenConfigured() public {
        address feeService = makeAddr("feeService");
        vm.prank(owner);
        extension.setTokenMessengerWithFees(feeService);

        ICctpExtensionV2.SponsoredQuotedDepositForBurnData memory dep =
            _buildQuotedDepositData(1000, new bytes(0), abi.encode("signed quote"));
        bytes32 authNonce = _deriveQuotedAuthNonce(depositor, 1000, 0, type(uint256).max, dep);
        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom memory auth = _buildAuthData(depositor, 1000, authNonce);

        mockToken.mint(depositor, 1000);

        // Mock fee service validation (zero fee, reusable quote)
        _mockFeeServiceValidation(feeService, 0, 0);

        // Mock the fee service call
        vm.mockCall(
            feeService,
            abi.encodeWithSignature(
                "depositForBurnWithFees(uint256,uint32,bytes32,address,bytes32,(((string,bytes32,uint256)[],uint256,address,uint256,bytes),address))"
            ),
            abi.encode()
        );

        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[] memory authArr =
            new ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[](1);
        authArr[0] = auth;
        ICctpExtensionV2.SponsoredQuotedDepositForBurnData[] memory depositArr =
            new ICctpExtensionV2.SponsoredQuotedDepositForBurnData[](1);
        depositArr[0] = dep;

        vm.expectEmit(true, true, true, true, address(extension));
        emit SponsoredDepositForBurn(auth.authNonce, depositor, dep.mintRecipient, dep.destinationDomain, 1000);

        vm.prank(caller);
        extension.batchSponsorQuotedDepositForBurn(authArr, depositArr);
    }

    function test_batchSponsorQuotedDepositForBurn_routesToFeeServiceWithHook() public {
        address feeService = makeAddr("feeService");
        vm.prank(owner);
        extension.setTokenMessengerWithFees(feeService);

        bytes memory hookData = abi.encode("hook");
        ICctpExtensionV2.SponsoredQuotedDepositForBurnData memory dep =
            _buildQuotedDepositData(1000, hookData, abi.encode("signed quote"));
        bytes32 authNonce = _deriveQuotedAuthNonce(depositor, 1000, 0, type(uint256).max, dep);
        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom memory auth = _buildAuthData(depositor, 1000, authNonce);

        mockToken.mint(depositor, 1000);

        // Mock fee service validation (zero fee, reusable quote)
        _mockFeeServiceValidation(feeService, 0, 0);

        // Mock the fee service hook call
        vm.mockCall(
            feeService,
            abi.encodeWithSignature(
                "depositForBurnWithHookAndFees(uint256,uint32,bytes32,address,bytes32,bytes,(((string,bytes32,uint256)[],uint256,address,uint256,bytes),address))"
            ),
            abi.encode()
        );

        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[] memory authArr =
            new ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[](1);
        authArr[0] = auth;
        ICctpExtensionV2.SponsoredQuotedDepositForBurnData[] memory depositArr =
            new ICctpExtensionV2.SponsoredQuotedDepositForBurnData[](1);
        depositArr[0] = dep;

        vm.expectEmit(true, true, true, true, address(extension));
        emit SponsoredDepositForBurn(auth.authNonce, depositor, dep.mintRecipient, dep.destinationDomain, 1000);

        vm.prank(caller);
        extension.batchSponsorQuotedDepositForBurn(authArr, depositArr);
    }

    // ========================= Rescuable Tests =========================

    function test_rescueERC20_succeeds() public {
        // Send tokens directly to the contract (simulating stuck tokens)
        mockToken.mint(address(extension), 500);

        address recipient = makeAddr("rescueRecipient");
        vm.prank(rescuer);
        extension.rescueERC20(IERC20(address(mockToken)), recipient, 500);
        assertEq(mockToken.balanceOf(recipient), 500);
        assertEq(mockToken.balanceOf(address(extension)), 0);
    }

    function test_rescueERC20_revertsIfNotRescuer() public {
        mockToken.mint(address(extension), 500);
        vm.prank(caller);
        vm.expectRevert();
        extension.rescueERC20(IERC20(address(mockToken)), caller, 500);
    }

    function test_rescueERC20_revertsIfRecipientIsZeroAddress() public {
        mockToken.mint(address(extension), 500);
        vm.prank(rescuer);
        vm.expectRevert();
        extension.rescueERC20(IERC20(address(mockToken)), address(0), 500);
    }

    function test_rescueERC20_revertsIfRecipientIsSelf() public {
        mockToken.mint(address(extension), 500);
        vm.prank(rescuer);
        vm.expectRevert();
        extension.rescueERC20(IERC20(address(mockToken)), address(extension), 500);
    }

    // ========================= Ownership Tests =========================

    function test_transferOwnership_succeeds() public {
        address newOwner = makeAddr("newOwner");
        vm.prank(owner);
        extension.transferOwnership(newOwner);
        vm.prank(newOwner);
        extension.acceptOwnership();
        assertEq(extension.owner(), newOwner);
    }

    function test_transferOwnership_revertsIfNotOwner() public {
        vm.prank(caller);
        vm.expectRevert();
        extension.transferOwnership(makeAddr("newOwner"));
    }

    function test_renounceOwnership_alwaysReverts() public {
        vm.prank(owner);
        vm.expectRevert("CctpExtensionV2: renounce disabled");
        extension.renounceOwnership();
    }

    function test_renounceOwnership_revertsForNonOwnerToo() public {
        vm.prank(caller);
        vm.expectRevert("CctpExtensionV2: renounce disabled");
        extension.renounceOwnership();
    }

    // ========================= Pausable Tests =========================

    function test_initialize_setsPauserCorrectly() public view {
        assertEq(extension.pauser(), pauser);
    }

    function test_initialize_revertsIfPauserIsZeroAddress() public {
        CctpExtensionV2 impl = new CctpExtensionV2();
        vm.expectRevert(abi.encodeWithSelector(CctpExtensionV2.InvalidAddress.selector, "pauser"));
        new ERC1967Proxy(
            address(impl),
            abi.encodeCall(
                CctpExtensionV2.initialize,
                CctpExtensionV2.InitParams({
                    owner: owner,
                    pauser: address(0),
                    rescuer: rescuer,
                    tokenMessenger: tokenMessengerAddr,
                    token: address(mockToken),
                    tokenMessengerWithFees: address(0)
                })
            )
        );
    }

    function test_initialize_emitsPauserChangedEvent() public {
        CctpExtensionV2 impl = new CctpExtensionV2();
        address predictedProxy = vm.computeCreateAddress(address(this), vm.getNonce(address(this)));
        vm.expectEmit(true, true, true, true, predictedProxy);
        emit PauserChanged(address(0), pauser);
        new ERC1967Proxy(
            address(impl),
            abi.encodeCall(
                CctpExtensionV2.initialize,
                CctpExtensionV2.InitParams({
                    owner: owner,
                    pauser: pauser,
                    rescuer: rescuer,
                    tokenMessenger: tokenMessengerAddr,
                    token: address(mockToken),
                    tokenMessengerWithFees: address(0)
                })
            )
        );
    }

    function test_pause_blocksDeposits() public {
        (
            ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom memory auth,
            ICctpExtensionV2.SponsoredDepositForBurnData memory dep
        ) = _buildMatchingPair(depositor, 1000, new bytes(0));

        mockToken.mint(depositor, 1000);
        _mockDepositForBurnSuccess();

        // Pause (by pauser, not owner)
        vm.prank(pauser);
        extension.pause();
        assertTrue(extension.paused());

        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[] memory authArr =
            new ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[](1);
        authArr[0] = auth;
        ICctpExtensionV2.SponsoredDepositForBurnData[] memory depositArr =
            new ICctpExtensionV2.SponsoredDepositForBurnData[](1);
        depositArr[0] = dep;

        // Deposit should revert when paused
        vm.prank(caller);
        vm.expectRevert(); // EnforcedPause()
        extension.batchSponsorDepositForBurn(authArr, depositArr);
    }

    function test_unpause_allowsDepositsAgain() public {
        (
            ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom memory auth,
            ICctpExtensionV2.SponsoredDepositForBurnData memory dep
        ) = _buildMatchingPair(depositor, 1000, new bytes(0));

        mockToken.mint(depositor, 1000);
        _mockDepositForBurnSuccess();

        // Pause then unpause (both by pauser)
        vm.prank(pauser);
        extension.pause();
        assertTrue(extension.paused());

        vm.prank(pauser);
        extension.unpause();
        assertFalse(extension.paused());

        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[] memory authArr =
            new ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[](1);
        authArr[0] = auth;
        ICctpExtensionV2.SponsoredDepositForBurnData[] memory depositArr =
            new ICctpExtensionV2.SponsoredDepositForBurnData[](1);
        depositArr[0] = dep;

        // Should succeed after unpause
        vm.prank(caller);
        extension.batchSponsorDepositForBurn(authArr, depositArr);
    }

    function test_pause_revertsIfNotPauser() public {
        vm.prank(caller);
        vm.expectRevert(abi.encodeWithSelector(Pausing.UnauthorizedPauser.selector, caller));
        extension.pause();
    }

    function test_pause_revertsIfOwnerButNotPauser() public {
        vm.prank(owner);
        vm.expectRevert(abi.encodeWithSelector(Pausing.UnauthorizedPauser.selector, owner));
        extension.pause();
    }

    function test_unpause_revertsIfNotPauser() public {
        vm.prank(pauser);
        extension.pause();

        vm.prank(caller);
        vm.expectRevert(abi.encodeWithSelector(Pausing.UnauthorizedPauser.selector, caller));
        extension.unpause();
    }

    function test_updatePauser_succeeds() public {
        address newPauser = makeAddr("newPauser");
        vm.prank(owner);
        extension.updatePauser(newPauser);
        assertEq(extension.pauser(), newPauser);
    }

    function test_updatePauser_emitsEvent() public {
        address newPauser = makeAddr("newPauser");
        vm.expectEmit(true, true, true, true, address(extension));
        emit PauserChanged(pauser, newPauser);
        vm.prank(owner);
        extension.updatePauser(newPauser);
    }

    function test_updatePauser_revertsIfNotOwner() public {
        vm.prank(caller);
        vm.expectRevert();
        extension.updatePauser(makeAddr("newPauser"));
    }

    function test_updatePauser_revertsIfZeroAddress() public {
        vm.prank(owner);
        vm.expectRevert(Pausing.ZeroPauserAddress.selector);
        extension.updatePauser(address(0));
    }

    function test_updateRescuer_succeeds() public {
        address newRescuer = makeAddr("newRescuer");
        vm.prank(owner);
        extension.updateRescuer(newRescuer);
        assertEq(extension.rescuer(), newRescuer);
    }

    function test_updateRescuer_revertsIfZeroAddress() public {
        vm.prank(owner);
        vm.expectRevert(Rescuable.ZeroRescuerAddress.selector);
        extension.updateRescuer(address(0));
    }

    function test_implementation_cannotBeInitializedDirectly() public {
        CctpExtensionV2 impl = new CctpExtensionV2();
        vm.expectRevert(bytes4(0xf92ee8a9)); // InvalidInitialization()
        impl.initialize(
            CctpExtensionV2.InitParams({
                owner: owner,
                pauser: pauser,
                rescuer: rescuer,
                tokenMessenger: tokenMessengerAddr,
                token: address(mockToken),
                tokenMessengerWithFees: address(0)
            })
        );
    }

    function test_pause_rescueStillWorksWhenPaused() public {
        mockToken.mint(address(extension), 500);

        vm.prank(pauser);
        extension.pause();

        // Rescue should still work even when paused
        address recipient = makeAddr("rescueRecipient");
        vm.prank(rescuer);
        extension.rescueERC20(IERC20(address(mockToken)), recipient, 500);
        assertEq(mockToken.balanceOf(recipient), 500);
    }

    // ========================= UUPS Upgrade Tests =========================

    function test_upgradeToAndCall_revertsIfNotOwner() public {
        address newImpl = address(new CctpExtensionV2());
        vm.prank(caller);
        vm.expectRevert();
        extension.upgradeToAndCall(newImpl, "");
    }

    function test_upgrade_preservesAllState() public {
        // Deploy behind a real ERC1967 proxy
        CctpExtensionV2 impl = new CctpExtensionV2();
        address feeService = makeAddr("feeService");
        bytes memory initData = abi.encodeCall(
            CctpExtensionV2.initialize,
            CctpExtensionV2.InitParams({
                owner: owner,
                pauser: pauser,
                rescuer: rescuer,
                tokenMessenger: tokenMessengerAddr,
                token: address(mockToken),
                tokenMessengerWithFees: feeService
            })
        );
        ERC1967Proxy proxy = new ERC1967Proxy(address(impl), initData);
        CctpExtensionV2 proxied = CctpExtensionV2(address(proxy));

        // Verify state is set
        assertEq(proxied.owner(), owner);
        assertEq(proxied.pauser(), pauser);
        assertEq(proxied.rescuer(), rescuer);
        assertEq(proxied.tokenMessenger(), tokenMessengerAddr);
        assertEq(proxied.token(), address(mockToken));
        assertEq(proxied.tokenMessengerWithFees(), feeService);

        // Upgrade to a new implementation
        CctpExtensionV2 newImpl = new CctpExtensionV2();
        vm.prank(owner);
        proxied.upgradeToAndCall(address(newImpl), "");

        // Verify all state is preserved after upgrade
        assertEq(proxied.owner(), owner);
        assertEq(proxied.pauser(), pauser);
        assertEq(proxied.rescuer(), rescuer);
        assertEq(proxied.tokenMessenger(), tokenMessengerAddr);
        assertEq(proxied.token(), address(mockToken));
        assertEq(proxied.tokenMessengerWithFees(), feeService);
    }

    // ========================= Fuzz Tests =========================

    function testFuzz_batchSponsorDepositForBurn_varyingAmounts(uint256 amount) public {
        amount = bound(amount, 1e6, 1000e6);

        (
            ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom memory auth,
            ICctpExtensionV2.SponsoredDepositForBurnData memory dep
        ) = _buildMatchingPair(depositor, amount, new bytes(0));

        mockToken.mint(depositor, amount);
        _mockDepositForBurnSuccess();

        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[] memory authArr =
            new ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[](1);
        authArr[0] = auth;
        ICctpExtensionV2.SponsoredDepositForBurnData[] memory depositArr =
            new ICctpExtensionV2.SponsoredDepositForBurnData[](1);
        depositArr[0] = dep;

        vm.expectEmit(true, true, true, true, address(extension));
        emit SponsoredDepositForBurn(auth.authNonce, depositor, dep.mintRecipient, dep.destinationDomain, amount);

        vm.prank(caller);
        extension.batchSponsorDepositForBurn(authArr, depositArr);
    }

    function testFuzz_batchSponsorDepositForBurn_varyingAmountsWithHook(uint256 amount, uint256 hookDataLength)
        public
    {
        amount = bound(amount, 1e6, 1000e6);
        hookDataLength = bound(hookDataLength, 1, 500);

        bytes memory hookData = new bytes(hookDataLength);
        for (uint256 i = 0; i < hookDataLength; i++) {
            hookData[i] = bytes1(uint8((i * 7 + 42) % 256));
        }

        (
            ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom memory auth,
            ICctpExtensionV2.SponsoredDepositForBurnData memory dep
        ) = _buildMatchingPair(depositor, amount, hookData);

        mockToken.mint(depositor, amount);
        _mockDepositForBurnWithHookSuccess();

        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[] memory authArr =
            new ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[](1);
        authArr[0] = auth;
        ICctpExtensionV2.SponsoredDepositForBurnData[] memory depositArr =
            new ICctpExtensionV2.SponsoredDepositForBurnData[](1);
        depositArr[0] = dep;

        vm.prank(caller);
        extension.batchSponsorDepositForBurn(authArr, depositArr);
    }

    // ========================= Batching Tests =========================

    function test_batchSponsorDepositForBurn_batching_1authTo4burns() public {
        (
            ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom memory auth,
            ICctpExtensionV2.SponsoredDepositForBurnData memory dep
        ) = _buildMatchingPairBatched(depositor, 1000, 250, new bytes(0));

        mockToken.mint(depositor, 1000);
        _mockDepositForBurnSuccess();

        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[] memory authArr =
            new ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[](1);
        authArr[0] = auth;
        ICctpExtensionV2.SponsoredDepositForBurnData[] memory depositArr =
            new ICctpExtensionV2.SponsoredDepositForBurnData[](1);
        depositArr[0] = dep;

        // Expect 4 burn events, each with burnAmount=250
        for (uint256 i = 0; i < 4; ++i) {
            vm.expectEmit(true, true, true, true, address(extension));
            emit SponsoredDepositForBurn(auth.authNonce, depositor, dep.mintRecipient, dep.destinationDomain, 250);
        }

        vm.prank(caller);
        extension.batchSponsorDepositForBurn(authArr, depositArr);

        // Single receiveWithAuthorization pulls full 1000
        assertEq(mockToken.balanceOf(depositor), 0);
    }

    function test_batchSponsorDepositForBurn_batching_1authTo2burns() public {
        (
            ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom memory auth,
            ICctpExtensionV2.SponsoredDepositForBurnData memory dep
        ) = _buildMatchingPairBatched(depositor, 1000, 500, new bytes(0));

        mockToken.mint(depositor, 1000);
        _mockDepositForBurnSuccess();

        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[] memory authArr =
            new ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[](1);
        authArr[0] = auth;
        ICctpExtensionV2.SponsoredDepositForBurnData[] memory depositArr =
            new ICctpExtensionV2.SponsoredDepositForBurnData[](1);
        depositArr[0] = dep;

        vm.expectEmit(true, true, true, true, address(extension));
        emit SponsoredDepositForBurn(auth.authNonce, depositor, dep.mintRecipient, dep.destinationDomain, 500);
        vm.expectEmit(true, true, true, true, address(extension));
        emit SponsoredDepositForBurn(auth.authNonce, depositor, dep.mintRecipient, dep.destinationDomain, 500);

        vm.prank(caller);
        extension.batchSponsorDepositForBurn(authArr, depositArr);
    }

    function test_batchSponsorDepositForBurn_batching_equalAmounts_1burn() public {
        // Regression: 1:1 case still works (burnCount = 1)
        (
            ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom memory auth,
            ICctpExtensionV2.SponsoredDepositForBurnData memory dep
        ) = _buildMatchingPairBatched(depositor, 1000, 1000, new bytes(0));

        mockToken.mint(depositor, 1000);
        _mockDepositForBurnSuccess();

        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[] memory authArr =
            new ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[](1);
        authArr[0] = auth;
        ICctpExtensionV2.SponsoredDepositForBurnData[] memory depositArr =
            new ICctpExtensionV2.SponsoredDepositForBurnData[](1);
        depositArr[0] = dep;

        vm.expectEmit(true, true, true, true, address(extension));
        emit SponsoredDepositForBurn(auth.authNonce, depositor, dep.mintRecipient, dep.destinationDomain, 1000);

        vm.prank(caller);
        extension.batchSponsorDepositForBurn(authArr, depositArr);
    }

    function test_batchSponsorDepositForBurn_batching_revertsAmountNotDivisible() public {
        (
            ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom memory auth,
            ICctpExtensionV2.SponsoredDepositForBurnData memory dep
        ) = _buildMatchingPairBatched(depositor, 1000, 300, new bytes(0));

        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[] memory authArr =
            new ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[](1);
        authArr[0] = auth;
        ICctpExtensionV2.SponsoredDepositForBurnData[] memory depositArr =
            new ICctpExtensionV2.SponsoredDepositForBurnData[](1);
        depositArr[0] = dep;

        vm.prank(caller);
        vm.expectRevert(CctpExtensionV2.AmountNotDivisible.selector);
        extension.batchSponsorDepositForBurn(authArr, depositArr);
    }

    function test_batchSponsorDepositForBurn_batching_revertsAuthAmountZero() public {
        // depositData.amount = 100, authData.amount = 0
        ICctpExtensionV2.SponsoredDepositForBurnData memory dep = _buildDepositData(100, new bytes(0));
        bytes32 authNonce = _deriveAuthNonce(depositor, 0, 0, type(uint256).max, dep);
        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom memory auth = _buildAuthData(depositor, 0, authNonce);

        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[] memory authArr =
            new ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[](1);
        authArr[0] = auth;
        ICctpExtensionV2.SponsoredDepositForBurnData[] memory depositArr =
            new ICctpExtensionV2.SponsoredDepositForBurnData[](1);
        depositArr[0] = dep;

        vm.prank(caller);
        vm.expectRevert(CctpExtensionV2.ZeroAmount.selector);
        extension.batchSponsorDepositForBurn(authArr, depositArr);
    }

    function test_batchSponsorDepositForBurn_batching_callsDepositForBurnNTimes() public {
        (
            ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom memory auth,
            ICctpExtensionV2.SponsoredDepositForBurnData memory dep
        ) = _buildMatchingPairBatched(depositor, 1000, 250, new bytes(0));

        mockToken.mint(depositor, 1000);
        _mockDepositForBurnSuccess();

        // Expect depositForBurn called exactly 4 times with amount=250
        vm.expectCall(
            tokenMessengerAddr,
            abi.encodeCall(
                ITokenMessengerV2.depositForBurn,
                (
                    250,
                    dep.destinationDomain,
                    dep.mintRecipient,
                    address(mockToken),
                    dep.destinationCaller,
                    dep.maxFee,
                    dep.minFinalityThreshold
                )
            ),
            4 // expected call count
        );

        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[] memory authArr =
            new ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[](1);
        authArr[0] = auth;
        ICctpExtensionV2.SponsoredDepositForBurnData[] memory depositArr =
            new ICctpExtensionV2.SponsoredDepositForBurnData[](1);
        depositArr[0] = dep;

        vm.prank(caller);
        extension.batchSponsorDepositForBurn(authArr, depositArr);
    }

    function test_batchSponsorDepositForBurn_batching_withHookData() public {
        bytes memory hookData = abi.encode("test hook data");
        (
            ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom memory auth,
            ICctpExtensionV2.SponsoredDepositForBurnData memory dep
        ) = _buildMatchingPairBatched(depositor, 900, 300, hookData);

        mockToken.mint(depositor, 900);
        _mockDepositForBurnWithHookSuccess();

        // Expect 3 burn events
        for (uint256 i = 0; i < 3; ++i) {
            vm.expectEmit(true, true, true, true, address(extension));
            emit SponsoredDepositForBurn(auth.authNonce, depositor, dep.mintRecipient, dep.destinationDomain, 300);
        }

        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[] memory authArr =
            new ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[](1);
        authArr[0] = auth;
        ICctpExtensionV2.SponsoredDepositForBurnData[] memory depositArr =
            new ICctpExtensionV2.SponsoredDepositForBurnData[](1);
        depositArr[0] = dep;

        vm.prank(caller);
        extension.batchSponsorDepositForBurn(authArr, depositArr);
    }

    function test_batchSponsorQuotedDepositForBurn_batching_withSignedQuote() public {
        address feeService = makeAddr("feeService");
        vm.prank(owner);
        extension.setTokenMessengerWithFees(feeService);

        // Build batched pair with signedQuote (Mode B)
        ICctpExtensionV2.SponsoredQuotedDepositForBurnData memory dep =
            _buildQuotedDepositData(500, new bytes(0), abi.encode("signed quote"));
        bytes32 authNonce = _deriveQuotedAuthNonce(depositor, 1000, 0, type(uint256).max, dep);
        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom memory auth = _buildAuthData(depositor, 1000, authNonce);

        mockToken.mint(depositor, 1000);

        // Mock fee service validation (zero fee, reusable quote)
        _mockFeeServiceValidation(feeService, 0, 0);

        // Mock the fee service call
        vm.mockCall(
            feeService,
            abi.encodeWithSignature(
                "depositForBurnWithFees(uint256,uint32,bytes32,address,bytes32,(((string,bytes32,uint256)[],uint256,address,uint256,bytes),address))"
            ),
            abi.encode()
        );

        // Expect 2 burn events (1000 / 500 = 2)
        vm.expectEmit(true, true, true, true, address(extension));
        emit SponsoredDepositForBurn(auth.authNonce, depositor, dep.mintRecipient, dep.destinationDomain, 500);
        vm.expectEmit(true, true, true, true, address(extension));
        emit SponsoredDepositForBurn(auth.authNonce, depositor, dep.mintRecipient, dep.destinationDomain, 500);

        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[] memory authArr =
            new ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[](1);
        authArr[0] = auth;
        ICctpExtensionV2.SponsoredQuotedDepositForBurnData[] memory depositArr =
            new ICctpExtensionV2.SponsoredQuotedDepositForBurnData[](1);
        depositArr[0] = dep;

        vm.prank(caller);
        extension.batchSponsorQuotedDepositForBurn(authArr, depositArr);
    }

    function test_batchSponsorDepositForBurn_batching_multiplePairsInBatch() public {
        address depositor2 = makeAddr("depositor2");

        // First entry: 1000 auth, 500 deposit = 2 burns
        (
            ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom memory auth1,
            ICctpExtensionV2.SponsoredDepositForBurnData memory dep1
        ) = _buildMatchingPairBatched(depositor, 1000, 500, new bytes(0));

        // Second entry: 900 auth, 300 deposit = 3 burns
        (
            ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom memory auth2,
            ICctpExtensionV2.SponsoredDepositForBurnData memory dep2
        ) = _buildMatchingPairBatched(depositor2, 900, 300, new bytes(0));

        mockToken.mint(depositor, 1000);
        mockToken.mint(depositor2, 900);
        _mockDepositForBurnSuccess();

        // Expect 2 events for first entry, 3 for second = 5 total
        vm.expectEmit(true, true, true, true, address(extension));
        emit SponsoredDepositForBurn(auth1.authNonce, depositor, dep1.mintRecipient, dep1.destinationDomain, 500);
        vm.expectEmit(true, true, true, true, address(extension));
        emit SponsoredDepositForBurn(auth1.authNonce, depositor, dep1.mintRecipient, dep1.destinationDomain, 500);
        vm.expectEmit(true, true, true, true, address(extension));
        emit SponsoredDepositForBurn(auth2.authNonce, depositor2, dep2.mintRecipient, dep2.destinationDomain, 300);
        vm.expectEmit(true, true, true, true, address(extension));
        emit SponsoredDepositForBurn(auth2.authNonce, depositor2, dep2.mintRecipient, dep2.destinationDomain, 300);
        vm.expectEmit(true, true, true, true, address(extension));
        emit SponsoredDepositForBurn(auth2.authNonce, depositor2, dep2.mintRecipient, dep2.destinationDomain, 300);

        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[] memory authArr =
            new ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[](2);
        authArr[0] = auth1;
        authArr[1] = auth2;
        ICctpExtensionV2.SponsoredDepositForBurnData[] memory depositArr =
            new ICctpExtensionV2.SponsoredDepositForBurnData[](2);
        depositArr[0] = dep1;
        depositArr[1] = dep2;

        vm.prank(caller);
        extension.batchSponsorDepositForBurn(authArr, depositArr);
    }

    function testFuzz_batchSponsorDepositForBurn_batching_varyingBurnCounts(uint256 burnCount) public {
        burnCount = bound(burnCount, 1, 20);
        uint256 depositAmount = 100e6; // 100 USDC per burn
        uint256 authAmount = depositAmount * burnCount;

        (
            ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom memory auth,
            ICctpExtensionV2.SponsoredDepositForBurnData memory dep
        ) = _buildMatchingPairBatched(depositor, authAmount, depositAmount, new bytes(0));

        mockToken.mint(depositor, authAmount);
        _mockDepositForBurnSuccess();

        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[] memory authArr =
            new ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[](1);
        authArr[0] = auth;
        ICctpExtensionV2.SponsoredDepositForBurnData[] memory depositArr =
            new ICctpExtensionV2.SponsoredDepositForBurnData[](1);
        depositArr[0] = dep;

        vm.prank(caller);
        extension.batchSponsorDepositForBurn(authArr, depositArr);

        assertEq(mockToken.balanceOf(depositor), 0);
    }

    // ========================= Idempotency Narrowing Tests =========================

    function test_batchSponsorDepositForBurn_skipsWhenNonceConsumed() public {
        (
            ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom memory auth,
            ICctpExtensionV2.SponsoredDepositForBurnData memory dep
        ) = _buildMatchingPair(depositor, 1000, new bytes(0));

        mockToken.mint(depositor, 1000);
        mockToken.setAuthorizationState(depositor, auth.authNonce, true);

        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[] memory authArr =
            new ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[](1);
        authArr[0] = auth;
        ICctpExtensionV2.SponsoredDepositForBurnData[] memory depositArr =
            new ICctpExtensionV2.SponsoredDepositForBurnData[](1);
        depositArr[0] = dep;

        vm.expectEmit(true, true, true, true, address(extension));
        emit SponsoredDepositForBurnSkipped(auth.authNonce, depositor);

        vm.prank(caller);
        extension.batchSponsorDepositForBurn(authArr, depositArr);

        // Balance unchanged — no tokens pulled
        assertEq(mockToken.balanceOf(depositor), 1000);
    }

    function test_batchSponsorDepositForBurn_skipsWhenBalanceInsufficient() public {
        (
            ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom memory auth,
            ICctpExtensionV2.SponsoredDepositForBurnData memory dep
        ) = _buildMatchingPair(depositor, 1000, new bytes(0));

        // Mint less than needed
        mockToken.mint(depositor, 999);

        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[] memory authArr =
            new ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[](1);
        authArr[0] = auth;
        ICctpExtensionV2.SponsoredDepositForBurnData[] memory depositArr =
            new ICctpExtensionV2.SponsoredDepositForBurnData[](1);
        depositArr[0] = dep;

        vm.expectEmit(true, true, true, true, address(extension));
        emit SponsoredDepositForBurnSkipped(auth.authNonce, depositor);

        vm.prank(caller);
        extension.batchSponsorDepositForBurn(authArr, depositArr);

        // Balance unchanged
        assertEq(mockToken.balanceOf(depositor), 999);
    }

    function test_batchSponsorDepositForBurn_skipsWhenBalanceZero() public {
        (
            ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom memory auth,
            ICctpExtensionV2.SponsoredDepositForBurnData memory dep
        ) = _buildMatchingPair(depositor, 1000, new bytes(0));

        // No tokens minted

        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[] memory authArr =
            new ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[](1);
        authArr[0] = auth;
        ICctpExtensionV2.SponsoredDepositForBurnData[] memory depositArr =
            new ICctpExtensionV2.SponsoredDepositForBurnData[](1);
        depositArr[0] = dep;

        vm.expectEmit(true, true, true, true, address(extension));
        emit SponsoredDepositForBurnSkipped(auth.authNonce, depositor);

        vm.prank(caller);
        extension.batchSponsorDepositForBurn(authArr, depositArr);
    }

    function test_batchSponsorDepositForBurn_revertsOnNonSkippableAuthFailure() public {
        (
            ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom memory auth,
            ICctpExtensionV2.SponsoredDepositForBurnData memory dep
        ) = _buildMatchingPair(depositor, 1000, new bytes(0));

        mockToken.mint(depositor, 1000);
        // Simulate a non-skippable failure (expired auth, invalid sig, etc.)
        mockToken.setShouldRevertAuth(true);

        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[] memory authArr =
            new ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[](1);
        authArr[0] = auth;
        ICctpExtensionV2.SponsoredDepositForBurnData[] memory depositArr =
            new ICctpExtensionV2.SponsoredDepositForBurnData[](1);
        depositArr[0] = dep;

        // Batch reverts — no try/catch for non-skippable failures
        vm.prank(caller);
        vm.expectRevert("Authorization failed");
        extension.batchSponsorDepositForBurn(authArr, depositArr);
    }

    function test_batchSponsorDepositForBurn_mixSkipAndRevert() public {
        address depositor2 = makeAddr("depositor2");

        (
            ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom memory auth1,
            ICctpExtensionV2.SponsoredDepositForBurnData memory dep1
        ) = _buildMatchingPair(depositor, 1000, new bytes(0));
        (
            ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom memory auth2,
            ICctpExtensionV2.SponsoredDepositForBurnData memory dep2
        ) = _buildMatchingPair(depositor2, 2000, new bytes(0));

        // First entry: nonce consumed → would be skipped
        mockToken.setAuthorizationState(depositor, auth1.authNonce, true);

        // Second entry: has balance but auth fails (e.g., expired)
        mockToken.mint(depositor2, 2000);
        mockToken.setShouldRevertAuth(true);

        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[] memory authArr =
            new ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[](2);
        authArr[0] = auth1;
        authArr[1] = auth2;
        ICctpExtensionV2.SponsoredDepositForBurnData[] memory depositArr =
            new ICctpExtensionV2.SponsoredDepositForBurnData[](2);
        depositArr[0] = dep1;
        depositArr[1] = dep2;

        // Batch reverts because second entry hits a non-skippable failure
        vm.prank(caller);
        vm.expectRevert("Authorization failed");
        extension.batchSponsorDepositForBurn(authArr, depositArr);
    }

    function test_batchSponsorDepositForBurn_batchingSkipOnNonceConsumed_noBurnsExecuted() public {
        // Batched entry (burnCount=4), nonce consumed → 0 burns, 1 skip
        (
            ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom memory auth,
            ICctpExtensionV2.SponsoredDepositForBurnData memory dep
        ) = _buildMatchingPairBatched(depositor, 1000, 250, new bytes(0));

        mockToken.mint(depositor, 1000);
        mockToken.setAuthorizationState(depositor, auth.authNonce, true);

        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[] memory authArr =
            new ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[](1);
        authArr[0] = auth;
        ICctpExtensionV2.SponsoredDepositForBurnData[] memory depositArr =
            new ICctpExtensionV2.SponsoredDepositForBurnData[](1);
        depositArr[0] = dep;

        // Single skip event, no burn events
        vm.expectEmit(true, true, true, true, address(extension));
        emit SponsoredDepositForBurnSkipped(auth.authNonce, depositor);

        vm.prank(caller);
        extension.batchSponsorDepositForBurn(authArr, depositArr);

        // Balance unchanged
        assertEq(mockToken.balanceOf(depositor), 1000);
    }

    // ========================= Stateless Pre-check Tests =========================

    function test_batchSponsorDepositForBurn_revertsWhenMintRecipientZero() public {
        ICctpExtensionV2.SponsoredDepositForBurnData memory dep = ICctpExtensionV2.SponsoredDepositForBurnData({
            amount: 1000,
            destinationDomain: DOMAIN_HYPEREVM,
            mintRecipient: bytes32(0), // zero
            destinationCaller: bytes32(uint256(uint160(destinationCallerRaw))),
            maxFee: MAX_FEE,
            minFinalityThreshold: FINALITY_FAST_TRANSFER,
            hookData: new bytes(0)
        });
        bytes32 authNonce = _deriveAuthNonce(depositor, 1000, 0, type(uint256).max, dep);
        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom memory auth = _buildAuthData(depositor, 1000, authNonce);

        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[] memory authArr =
            new ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[](1);
        authArr[0] = auth;
        ICctpExtensionV2.SponsoredDepositForBurnData[] memory depositArr =
            new ICctpExtensionV2.SponsoredDepositForBurnData[](1);
        depositArr[0] = dep;

        vm.prank(caller);
        vm.expectRevert(CctpExtensionV2.ZeroMintRecipient.selector);
        extension.batchSponsorDepositForBurn(authArr, depositArr);
    }

    function test_batchSponsorDepositForBurn_revertsWhenMaxFeeEqualToAmount_modeA() public {
        // maxFee == depositData.amount
        ICctpExtensionV2.SponsoredDepositForBurnData memory dep = ICctpExtensionV2.SponsoredDepositForBurnData({
            amount: 1000,
            destinationDomain: DOMAIN_HYPEREVM,
            mintRecipient: bytes32(uint256(uint160(mintRecipientRaw))),
            destinationCaller: bytes32(uint256(uint160(destinationCallerRaw))),
            maxFee: 1000, // equal to amount
            minFinalityThreshold: FINALITY_FAST_TRANSFER,
            hookData: new bytes(0)
        });
        bytes32 authNonce = _deriveAuthNonce(depositor, 1000, 0, type(uint256).max, dep);
        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom memory auth = _buildAuthData(depositor, 1000, authNonce);

        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[] memory authArr =
            new ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[](1);
        authArr[0] = auth;
        ICctpExtensionV2.SponsoredDepositForBurnData[] memory depositArr =
            new ICctpExtensionV2.SponsoredDepositForBurnData[](1);
        depositArr[0] = dep;

        vm.prank(caller);
        vm.expectRevert(CctpExtensionV2.MaxFeeNotLessThanAmount.selector);
        extension.batchSponsorDepositForBurn(authArr, depositArr);
    }

    function test_batchSponsorDepositForBurn_revertsWhenMaxFeeGreaterThanAmount_modeA() public {
        ICctpExtensionV2.SponsoredDepositForBurnData memory dep = ICctpExtensionV2.SponsoredDepositForBurnData({
            amount: 1000,
            destinationDomain: DOMAIN_HYPEREVM,
            mintRecipient: bytes32(uint256(uint160(mintRecipientRaw))),
            destinationCaller: bytes32(uint256(uint160(destinationCallerRaw))),
            maxFee: 2000, // greater than amount
            minFinalityThreshold: FINALITY_FAST_TRANSFER,
            hookData: new bytes(0)
        });
        bytes32 authNonce = _deriveAuthNonce(depositor, 1000, 0, type(uint256).max, dep);
        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom memory auth = _buildAuthData(depositor, 1000, authNonce);

        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[] memory authArr =
            new ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[](1);
        authArr[0] = auth;
        ICctpExtensionV2.SponsoredDepositForBurnData[] memory depositArr =
            new ICctpExtensionV2.SponsoredDepositForBurnData[](1);
        depositArr[0] = dep;

        vm.prank(caller);
        vm.expectRevert(CctpExtensionV2.MaxFeeNotLessThanAmount.selector);
        extension.batchSponsorDepositForBurn(authArr, depositArr);
    }

    // NOTE: test_allowsMaxFeeEqualToAmount_modeB removed — Mode B now uses a separate
    // struct (SponsoredQuotedDepositForBurnData) that has no maxFee field at all, so
    // the scenario is structurally impossible.

    // ========================= Nonce Binding: Amount Split =========================

    function test_batchSponsorDepositForBurn_nonceBindingCoversAmountSplit() public {
        // Build pair with authAmount=1000, depositAmount=250
        (ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom memory auth,) =
            _buildMatchingPairBatched(depositor, 1000, 250, new bytes(0));

        // Tamper: change depositData.amount to 500 (different per-burn size)
        ICctpExtensionV2.SponsoredDepositForBurnData memory tamperedDeposit = _buildDepositData(500, new bytes(0));

        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[] memory authArr =
            new ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[](1);
        authArr[0] = auth;
        ICctpExtensionV2.SponsoredDepositForBurnData[] memory depositArr =
            new ICctpExtensionV2.SponsoredDepositForBurnData[](1);
        depositArr[0] = tamperedDeposit;

        vm.prank(caller);
        vm.expectRevert(CctpExtensionV2.AuthNonceMismatch.selector);
        extension.batchSponsorDepositForBurn(authArr, depositArr);
    }

    // ========================= Mode B Fee Validation Tests =========================

    /// @dev Helper: set up fee service, build Mode B deposit data with quote,
    ///      and configure fee mocks.
    function _setupModeBWithFees(uint256 authAmount, uint256 depositAmount, uint256 totalFee, uint256 quoteNonce)
        internal
        returns (
            address feeService,
            ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom memory auth,
            ICctpExtensionV2.SponsoredQuotedDepositForBurnData memory dep
        )
    {
        feeService = makeAddr("feeService");
        vm.prank(owner);
        extension.setTokenMessengerWithFees(feeService);

        dep = _buildQuotedDepositData(depositAmount, new bytes(0), abi.encode("signed quote"));
        bytes32 authNonce = _deriveQuotedAuthNonce(depositor, authAmount, 0, type(uint256).max, dep);
        auth = _buildAuthData(depositor, authAmount, authNonce);

        mockToken.mint(depositor, authAmount);
        _mockFeeServiceValidation(feeService, totalFee, quoteNonce);

        vm.mockCall(
            feeService,
            abi.encodeWithSignature(
                "depositForBurnWithFees(uint256,uint32,bytes32,address,bytes32,(((string,bytes32,uint256)[],uint256,address,uint256,bytes),address))"
            ),
            abi.encode()
        );
    }

    function test_modeB_reusableQuote_singleBurn_withFee() public {
        // authAmount = depositAmount + fee = 1000 + 50 = 1050, burnCount = 1
        (
            ,
            ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom memory auth,
            ICctpExtensionV2.SponsoredQuotedDepositForBurnData memory dep
        ) = _setupModeBWithFees(1050, 1000, 50, 0);

        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[] memory authArr =
            new ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[](1);
        authArr[0] = auth;
        ICctpExtensionV2.SponsoredQuotedDepositForBurnData[] memory depositArr =
            new ICctpExtensionV2.SponsoredQuotedDepositForBurnData[](1);
        depositArr[0] = dep;

        vm.expectEmit(true, true, true, true, address(extension));
        emit SponsoredDepositForBurn(auth.authNonce, depositor, dep.mintRecipient, dep.destinationDomain, 1000);

        vm.prank(caller);
        extension.batchSponsorQuotedDepositForBurn(authArr, depositArr);

        assertEq(mockToken.balanceOf(depositor), 0);
    }

    function test_modeB_reusableQuote_multipleBurns_withFee() public {
        // 3 burns: authAmount = (1000 + 50) * 3 = 3150, burnCount = 3
        (
            ,
            ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom memory auth,
            ICctpExtensionV2.SponsoredQuotedDepositForBurnData memory dep
        ) = _setupModeBWithFees(3150, 1000, 50, 0);

        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[] memory authArr =
            new ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[](1);
        authArr[0] = auth;
        ICctpExtensionV2.SponsoredQuotedDepositForBurnData[] memory depositArr =
            new ICctpExtensionV2.SponsoredQuotedDepositForBurnData[](1);
        depositArr[0] = dep;

        // Expect 3 burn events
        for (uint256 i = 0; i < 3; ++i) {
            vm.expectEmit(true, true, true, true, address(extension));
            emit SponsoredDepositForBurn(auth.authNonce, depositor, dep.mintRecipient, dep.destinationDomain, 1000);
        }

        vm.prank(caller);
        extension.batchSponsorQuotedDepositForBurn(authArr, depositArr);

        assertEq(mockToken.balanceOf(depositor), 0);
    }

    function test_modeB_reusableQuote_revertsWhenAmountNotDivisibleWithFees() public {
        // authAmount = 3100, perBurnCost = 1000 + 50 = 1050, 3100 % 1050 != 0
        (
            ,
            ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom memory auth,
            ICctpExtensionV2.SponsoredQuotedDepositForBurnData memory dep
        ) = _setupModeBWithFees(3100, 1000, 50, 0);

        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[] memory authArr =
            new ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[](1);
        authArr[0] = auth;
        ICctpExtensionV2.SponsoredQuotedDepositForBurnData[] memory depositArr =
            new ICctpExtensionV2.SponsoredQuotedDepositForBurnData[](1);
        depositArr[0] = dep;

        vm.prank(caller);
        vm.expectRevert(CctpExtensionV2.FeeInclusiveAmountNotDivisible.selector);
        extension.batchSponsorQuotedDepositForBurn(authArr, depositArr);
    }

    function test_modeB_nonReusableQuote_singleBurn_succeeds() public {
        // Non-reusable (nonce=1): authAmount = 1050 >= 1000 + 50, burnCount = 1
        (
            ,
            ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom memory auth,
            ICctpExtensionV2.SponsoredQuotedDepositForBurnData memory dep
        ) = _setupModeBWithFees(1050, 1000, 50, 1);

        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[] memory authArr =
            new ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[](1);
        authArr[0] = auth;
        ICctpExtensionV2.SponsoredQuotedDepositForBurnData[] memory depositArr =
            new ICctpExtensionV2.SponsoredQuotedDepositForBurnData[](1);
        depositArr[0] = dep;

        vm.expectEmit(true, true, true, true, address(extension));
        emit SponsoredDepositForBurn(auth.authNonce, depositor, dep.mintRecipient, dep.destinationDomain, 1000);

        vm.prank(caller);
        extension.batchSponsorQuotedDepositForBurn(authArr, depositArr);
    }

    function test_modeB_nonReusableQuote_revertsWhenAuthInsufficient() public {
        // Non-reusable (nonce=1): authAmount = 1000 < 1000 + 50 = 1050
        (
            ,
            ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom memory auth,
            ICctpExtensionV2.SponsoredQuotedDepositForBurnData memory dep
        ) = _setupModeBWithFees(1000, 1000, 50, 1);

        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[] memory authArr =
            new ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[](1);
        authArr[0] = auth;
        ICctpExtensionV2.SponsoredQuotedDepositForBurnData[] memory depositArr =
            new ICctpExtensionV2.SponsoredQuotedDepositForBurnData[](1);
        depositArr[0] = dep;

        vm.prank(caller);
        vm.expectRevert(CctpExtensionV2.AuthAmountMismatchForFees.selector);
        extension.batchSponsorQuotedDepositForBurn(authArr, depositArr);
    }

    function test_modeB_nonReusableQuote_revertsOnExcessAuth() public {
        // Non-reusable (nonce=1): authAmount = 2100 but perBurnCost = 1050.
        // Strict exact match rejects excess to prevent tokens stuck in contract.
        (
            ,
            ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom memory auth,
            ICctpExtensionV2.SponsoredQuotedDepositForBurnData memory dep
        ) = _setupModeBWithFees(2100, 1000, 50, 1);

        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[] memory authArr =
            new ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[](1);
        authArr[0] = auth;
        ICctpExtensionV2.SponsoredQuotedDepositForBurnData[] memory depositArr =
            new ICctpExtensionV2.SponsoredQuotedDepositForBurnData[](1);
        depositArr[0] = dep;

        vm.prank(caller);
        vm.expectRevert(CctpExtensionV2.AuthAmountMismatchForFees.selector);
        extension.batchSponsorQuotedDepositForBurn(authArr, depositArr);
    }

    function test_modeB_reusableQuote_zeroFee_behavesLikeModeA() public {
        // Reusable with zero fee: should behave like Mode A batching
        // authAmount = 2000, depositAmount = 1000, fee = 0, burnCount = 2
        (
            ,
            ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom memory auth,
            ICctpExtensionV2.SponsoredQuotedDepositForBurnData memory dep
        ) = _setupModeBWithFees(2000, 1000, 0, 0);

        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[] memory authArr =
            new ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[](1);
        authArr[0] = auth;
        ICctpExtensionV2.SponsoredQuotedDepositForBurnData[] memory depositArr =
            new ICctpExtensionV2.SponsoredQuotedDepositForBurnData[](1);
        depositArr[0] = dep;

        vm.expectEmit(true, true, true, true, address(extension));
        emit SponsoredDepositForBurn(auth.authNonce, depositor, dep.mintRecipient, dep.destinationDomain, 1000);
        vm.expectEmit(true, true, true, true, address(extension));
        emit SponsoredDepositForBurn(auth.authNonce, depositor, dep.mintRecipient, dep.destinationDomain, 1000);

        vm.prank(caller);
        extension.batchSponsorQuotedDepositForBurn(authArr, depositArr);
    }

    function testFuzz_modeB_reusableQuote_varyingBurnCountsWithFee(uint256 burnCount, uint256 fee) public {
        burnCount = bound(burnCount, 1, 10);
        fee = bound(fee, 1, 1000);
        uint256 depositAmount = 10000;
        uint256 perBurnCost = depositAmount + fee;
        uint256 authAmount = perBurnCost * burnCount;

        (
            ,
            ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom memory auth,
            ICctpExtensionV2.SponsoredQuotedDepositForBurnData memory dep
        ) = _setupModeBWithFees(authAmount, depositAmount, fee, 0);

        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[] memory authArr =
            new ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[](1);
        authArr[0] = auth;
        ICctpExtensionV2.SponsoredQuotedDepositForBurnData[] memory depositArr =
            new ICctpExtensionV2.SponsoredQuotedDepositForBurnData[](1);
        depositArr[0] = dep;

        vm.prank(caller);
        extension.batchSponsorQuotedDepositForBurn(authArr, depositArr);

        assertEq(mockToken.balanceOf(depositor), 0);
    }

    function test_modeB_reusableQuote_withHookData_andFee() public {
        address feeService = makeAddr("feeService");
        vm.prank(owner);
        extension.setTokenMessengerWithFees(feeService);

        bytes memory hookData = abi.encode("test hook");
        ICctpExtensionV2.SponsoredQuotedDepositForBurnData memory dep =
            _buildQuotedDepositData(1000, hookData, abi.encode("signed quote"));
        // authAmount = 1000 + 50 fee = 1050
        bytes32 authNonce = _deriveQuotedAuthNonce(depositor, 1050, 0, type(uint256).max, dep);
        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom memory auth = _buildAuthData(depositor, 1050, authNonce);

        mockToken.mint(depositor, 1050);
        _mockFeeServiceValidation(feeService, 50, 0, true); // hasForward=true since hookData is non-empty

        vm.mockCall(
            feeService,
            abi.encodeWithSignature(
                "depositForBurnWithHookAndFees(uint256,uint32,bytes32,address,bytes32,bytes,(((string,bytes32,uint256)[],uint256,address,uint256,bytes),address))"
            ),
            abi.encode()
        );

        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[] memory authArr =
            new ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[](1);
        authArr[0] = auth;
        ICctpExtensionV2.SponsoredQuotedDepositForBurnData[] memory depositArr =
            new ICctpExtensionV2.SponsoredQuotedDepositForBurnData[](1);
        depositArr[0] = dep;

        vm.expectEmit(true, true, true, true, address(extension));
        emit SponsoredDepositForBurn(auth.authNonce, depositor, dep.mintRecipient, dep.destinationDomain, 1000);

        vm.prank(caller);
        extension.batchSponsorQuotedDepositForBurn(authArr, depositArr);
    }

    function test_modeB_multipleEntriesInBatch() public {
        address depositor2 = makeAddr("depositor2");
        address feeService = makeAddr("feeService");
        vm.prank(owner);
        extension.setTokenMessengerWithFees(feeService);

        // Entry 1: depositor, 1050 auth (1000 burn + 50 fee)
        ICctpExtensionV2.SponsoredQuotedDepositForBurnData memory dep1 =
            _buildQuotedDepositData(1000, new bytes(0), abi.encode("signed quote"));
        bytes32 authNonce1 = _deriveQuotedAuthNonce(depositor, 1050, 0, type(uint256).max, dep1);
        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom memory auth1 = _buildAuthData(depositor, 1050, authNonce1);

        // Entry 2: depositor2, single burn of 2000 + 50 per-burn fee = 2050 auth
        ICctpExtensionV2.SponsoredQuotedDepositForBurnData memory dep2 =
            _buildQuotedDepositData(2000, new bytes(0), abi.encode("signed quote"));
        bytes32 authNonce2 = _deriveQuotedAuthNonce(depositor2, 2050, 0, type(uint256).max, dep2);
        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom memory auth2 =
            _buildAuthData(depositor2, 2050, authNonce2);

        mockToken.mint(depositor, 1050);
        mockToken.mint(depositor2, 2050);
        _mockFeeServiceValidation(feeService, 50, 0);

        vm.mockCall(
            feeService,
            abi.encodeWithSignature(
                "depositForBurnWithFees(uint256,uint32,bytes32,address,bytes32,(((string,bytes32,uint256)[],uint256,address,uint256,bytes),address))"
            ),
            abi.encode()
        );

        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[] memory authArr =
            new ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[](2);
        authArr[0] = auth1;
        authArr[1] = auth2;
        ICctpExtensionV2.SponsoredQuotedDepositForBurnData[] memory depositArr =
            new ICctpExtensionV2.SponsoredQuotedDepositForBurnData[](2);
        depositArr[0] = dep1;
        depositArr[1] = dep2;

        vm.expectEmit(true, true, true, true, address(extension));
        emit SponsoredDepositForBurn(auth1.authNonce, depositor, dep1.mintRecipient, dep1.destinationDomain, 1000);
        vm.expectEmit(true, true, true, true, address(extension));
        emit SponsoredDepositForBurn(auth2.authNonce, depositor2, dep2.mintRecipient, dep2.destinationDomain, 2000);

        vm.prank(caller);
        extension.batchSponsorQuotedDepositForBurn(authArr, depositArr);

        // Both depositors' tokens pulled
        assertEq(mockToken.balanceOf(depositor), 0);
        assertEq(mockToken.balanceOf(depositor2), 0);
    }

    function test_modeB_reusableQuote_callsFeeServiceNTimes() public {
        // 4 burns with fee, verify vm.expectCall count
        (
            ,
            ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom memory auth,
            ICctpExtensionV2.SponsoredQuotedDepositForBurnData memory dep
        ) = _setupModeBWithFees(4200, 1000, 50, 0); // (1000+50)*4 = 4200

        // We can't easily use vm.expectCall with count on mocked calls,
        // but we can verify 4 events are emitted
        for (uint256 i = 0; i < 4; ++i) {
            vm.expectEmit(true, true, true, true, address(extension));
            emit SponsoredDepositForBurn(auth.authNonce, depositor, dep.mintRecipient, dep.destinationDomain, 1000);
        }

        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[] memory authArr =
            new ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[](1);
        authArr[0] = auth;
        ICctpExtensionV2.SponsoredQuotedDepositForBurnData[] memory depositArr =
            new ICctpExtensionV2.SponsoredQuotedDepositForBurnData[](1);
        depositArr[0] = dep;

        vm.prank(caller);
        extension.batchSponsorQuotedDepositForBurn(authArr, depositArr);

        assertEq(mockToken.balanceOf(depositor), 0);
    }

    function test_modeB_skipsWhenNonceConsumed() public {
        (
            ,
            ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom memory auth,
            ICctpExtensionV2.SponsoredQuotedDepositForBurnData memory dep
        ) = _setupModeBWithFees(1050, 1000, 50, 0);

        // Mark nonce as consumed
        mockToken.setAuthorizationState(depositor, auth.authNonce, true);

        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[] memory authArr =
            new ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[](1);
        authArr[0] = auth;
        ICctpExtensionV2.SponsoredQuotedDepositForBurnData[] memory depositArr =
            new ICctpExtensionV2.SponsoredQuotedDepositForBurnData[](1);
        depositArr[0] = dep;

        vm.expectEmit(true, true, true, true, address(extension));
        emit SponsoredDepositForBurnSkipped(auth.authNonce, depositor);

        vm.prank(caller);
        extension.batchSponsorQuotedDepositForBurn(authArr, depositArr);

        // Balance unchanged
        assertEq(mockToken.balanceOf(depositor), 1050);
    }

    function test_modeB_skipsWhenBalanceInsufficient() public {
        address feeService = makeAddr("feeService");
        vm.prank(owner);
        extension.setTokenMessengerWithFees(feeService);

        ICctpExtensionV2.SponsoredQuotedDepositForBurnData memory dep =
            _buildQuotedDepositData(1000, new bytes(0), abi.encode("signed quote"));
        bytes32 authNonce = _deriveQuotedAuthNonce(depositor, 1050, 0, type(uint256).max, dep);
        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom memory auth = _buildAuthData(depositor, 1050, authNonce);

        // Mint less than auth amount
        mockToken.mint(depositor, 500);
        _mockFeeServiceValidation(feeService, 50, 0);

        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[] memory authArr =
            new ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[](1);
        authArr[0] = auth;
        ICctpExtensionV2.SponsoredQuotedDepositForBurnData[] memory depositArr =
            new ICctpExtensionV2.SponsoredQuotedDepositForBurnData[](1);
        depositArr[0] = dep;

        vm.expectEmit(true, true, true, true, address(extension));
        emit SponsoredDepositForBurnSkipped(auth.authNonce, depositor);

        vm.prank(caller);
        extension.batchSponsorQuotedDepositForBurn(authArr, depositArr);

        // Balance unchanged
        assertEq(mockToken.balanceOf(depositor), 500);
    }

    function test_modeB_revertsOnNonSkippableAuthFailure() public {
        (
            ,
            ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom memory auth,
            ICctpExtensionV2.SponsoredQuotedDepositForBurnData memory dep
        ) = _setupModeBWithFees(1050, 1000, 50, 0);

        // Simulate non-skippable failure (expired, invalid sig, etc.)
        mockToken.setShouldRevertAuth(true);

        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[] memory authArr =
            new ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[](1);
        authArr[0] = auth;
        ICctpExtensionV2.SponsoredQuotedDepositForBurnData[] memory depositArr =
            new ICctpExtensionV2.SponsoredQuotedDepositForBurnData[](1);
        depositArr[0] = dep;

        vm.prank(caller);
        vm.expectRevert("Authorization failed");
        extension.batchSponsorQuotedDepositForBurn(authArr, depositArr);
    }

    function test_modeB_reusableQuote_revertsWhenZeroAuthAmount() public {
        address feeService = makeAddr("feeService");
        vm.prank(owner);
        extension.setTokenMessengerWithFees(feeService);

        ICctpExtensionV2.SponsoredQuotedDepositForBurnData memory dep =
            _buildQuotedDepositData(1000, new bytes(0), abi.encode("signed quote"));
        bytes32 authNonce = _deriveQuotedAuthNonce(depositor, 0, 0, type(uint256).max, dep);
        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom memory auth = _buildAuthData(depositor, 0, authNonce);

        _mockFeeServiceValidation(feeService, 50, 0);

        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[] memory authArr =
            new ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[](1);
        authArr[0] = auth;
        ICctpExtensionV2.SponsoredQuotedDepositForBurnData[] memory depositArr =
            new ICctpExtensionV2.SponsoredQuotedDepositForBurnData[](1);
        depositArr[0] = dep;

        vm.prank(caller);
        vm.expectRevert(CctpExtensionV2.ZeroAmount.selector);
        extension.batchSponsorQuotedDepositForBurn(authArr, depositArr);
    }

    function test_modeB_revertsWhenFeeTokenMismatch() public {
        address feeService = makeAddr("feeService");
        vm.prank(owner);
        extension.setTokenMessengerWithFees(feeService);

        ICctpExtensionV2.SponsoredQuotedDepositForBurnData memory dep =
            _buildQuotedDepositData(1000, new bytes(0), abi.encode("signed quote"));
        bytes32 authNonce = _deriveQuotedAuthNonce(depositor, 1050, 0, type(uint256).max, dep);
        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom memory auth = _buildAuthData(depositor, 1050, authNonce);

        mockToken.mint(depositor, 1050);

        // Mock feeManager() and decodeQuote() returning a quote with a DIFFERENT fee token
        address mockFeeManager = makeAddr("feeManager");
        address wrongToken = makeAddr("wrongToken");
        vm.mockCall(feeService, abi.encodeWithSignature("feeManager()"), abi.encode(mockFeeManager));

        IFeeManager.QuoteItem[] memory items = new IFeeManager.QuoteItem[](1);
        items[0] = IFeeManager.QuoteItem("FORWARD", bytes32(0), 50);
        IFeeManager.Quote memory quote =
            IFeeManager.Quote({items: items, expiry: 0, feeToken: wrongToken, nonce: 0, signature: ""});
        vm.mockCall(mockFeeManager, abi.encodeWithSignature("decodeQuote(bytes)"), abi.encode(quote));

        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[] memory authArr =
            new ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[](1);
        authArr[0] = auth;
        ICctpExtensionV2.SponsoredQuotedDepositForBurnData[] memory depositArr =
            new ICctpExtensionV2.SponsoredQuotedDepositForBurnData[](1);
        depositArr[0] = dep;

        vm.prank(caller);
        vm.expectRevert(CctpExtensionV2.FeeTokenMismatch.selector);
        extension.batchSponsorQuotedDepositForBurn(authArr, depositArr);
    }

    // ========================= Quote Item Type Validation Tests =========================

    function test_quotedDeposit_revertsOnUnrecognizedQuoteItemType() public {
        address feeService = makeAddr("feeService");
        vm.prank(owner);
        extension.setTokenMessengerWithFees(feeService);

        ICctpExtensionV2.SponsoredQuotedDepositForBurnData memory dep =
            _buildQuotedDepositData(1000, new bytes(0), abi.encode("signed quote"));
        bytes32 authNonce = _deriveQuotedAuthNonce(depositor, 1050, 0, type(uint256).max, dep);
        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom memory auth = _buildAuthData(depositor, 1050, authNonce);

        mockToken.mint(depositor, 1050);

        // Mock with unrecognized "RELAY" item type
        address mockFeeManager = makeAddr("feeManager");
        vm.mockCall(feeService, abi.encodeWithSignature("feeManager()"), abi.encode(mockFeeManager));

        IFeeManager.QuoteItem[] memory items = new IFeeManager.QuoteItem[](1);
        items[0] = IFeeManager.QuoteItem("RELAY", bytes32(0), 50);
        IFeeManager.Quote memory quote =
            IFeeManager.Quote({items: items, expiry: 0, feeToken: address(mockToken), nonce: 0, signature: ""});
        vm.mockCall(mockFeeManager, abi.encodeWithSignature("decodeQuote(bytes)"), abi.encode(quote));

        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[] memory authArr =
            new ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[](1);
        authArr[0] = auth;
        ICctpExtensionV2.SponsoredQuotedDepositForBurnData[] memory depositArr =
            new ICctpExtensionV2.SponsoredQuotedDepositForBurnData[](1);
        depositArr[0] = dep;

        vm.prank(caller);
        vm.expectRevert(CctpExtensionV2.UnrecognizedQuoteItemType.selector);
        extension.batchSponsorQuotedDepositForBurn(authArr, depositArr);
    }

    function test_quotedDeposit_revertsWhenForwardQuotedAndHookDataEmpty() public {
        address feeService = makeAddr("feeService");
        vm.prank(owner);
        extension.setTokenMessengerWithFees(feeService);

        // Empty hookData + FORWARD item → should revert
        ICctpExtensionV2.SponsoredQuotedDepositForBurnData memory dep =
            _buildQuotedDepositData(1000, new bytes(0), abi.encode("signed quote"));
        bytes32 authNonce = _deriveQuotedAuthNonce(depositor, 1050, 0, type(uint256).max, dep);
        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom memory auth = _buildAuthData(depositor, 1050, authNonce);

        mockToken.mint(depositor, 1050);

        // Mock with FORWARD item (hasForward=true)
        _mockFeeServiceValidation(feeService, 50, 0, true);

        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[] memory authArr =
            new ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[](1);
        authArr[0] = auth;
        ICctpExtensionV2.SponsoredQuotedDepositForBurnData[] memory depositArr =
            new ICctpExtensionV2.SponsoredQuotedDepositForBurnData[](1);
        depositArr[0] = dep;

        vm.prank(caller);
        vm.expectRevert(CctpExtensionV2.ForwardQuoteRequiresHookData.selector);
        extension.batchSponsorQuotedDepositForBurn(authArr, depositArr);
    }

    function test_quotedDeposit_succeedsWhenForwardQuotedAndHookDataProvided() public {
        address feeService = makeAddr("feeService");
        vm.prank(owner);
        extension.setTokenMessengerWithFees(feeService);

        // Non-empty hookData + FORWARD item → should succeed
        bytes memory hookData = abi.encode("forward hook");
        ICctpExtensionV2.SponsoredQuotedDepositForBurnData memory dep =
            _buildQuotedDepositData(1000, hookData, abi.encode("signed quote"));
        bytes32 authNonce = _deriveQuotedAuthNonce(depositor, 1050, 0, type(uint256).max, dep);
        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom memory auth = _buildAuthData(depositor, 1050, authNonce);

        mockToken.mint(depositor, 1050);

        // Mock with FORWARD item (hasForward=true)
        _mockFeeServiceValidation(feeService, 50, 0, true);

        // Mock the hook deposit call
        vm.mockCall(
            feeService,
            abi.encodeWithSignature(
                "depositForBurnWithHookAndFees(uint256,uint32,bytes32,address,bytes32,bytes,(((string,bytes32,uint256)[],uint256,address,uint256,bytes),address))"
            ),
            abi.encode()
        );

        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[] memory authArr =
            new ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[](1);
        authArr[0] = auth;
        ICctpExtensionV2.SponsoredQuotedDepositForBurnData[] memory depositArr =
            new ICctpExtensionV2.SponsoredQuotedDepositForBurnData[](1);
        depositArr[0] = dep;

        vm.expectEmit(true, true, true, true, address(extension));
        emit SponsoredDepositForBurn(auth.authNonce, depositor, dep.mintRecipient, dep.destinationDomain, 1000);

        vm.prank(caller);
        extension.batchSponsorQuotedDepositForBurn(authArr, depositArr);
    }

    function test_quotedDeposit_succeedsWhenNoForwardAndEmptyHookData() public {
        // PRE_FINALITY only + empty hookData → should succeed (no FORWARD, so hookData can be empty)
        (
            ,
            ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom memory auth,
            ICctpExtensionV2.SponsoredQuotedDepositForBurnData memory dep
        ) = _setupModeBWithFees(1050, 1000, 50, 0);

        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[] memory authArr =
            new ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[](1);
        authArr[0] = auth;
        ICctpExtensionV2.SponsoredQuotedDepositForBurnData[] memory depositArr =
            new ICctpExtensionV2.SponsoredQuotedDepositForBurnData[](1);
        depositArr[0] = dep;

        vm.expectEmit(true, true, true, true, address(extension));
        emit SponsoredDepositForBurn(auth.authNonce, depositor, dep.mintRecipient, dep.destinationDomain, 1000);

        vm.prank(caller);
        extension.batchSponsorQuotedDepositForBurn(authArr, depositArr);
    }

    function test_quotedDeposit_revertsOnMixedRecognizedAndUnrecognizedTypes() public {
        address feeService = makeAddr("feeService");
        vm.prank(owner);
        extension.setTokenMessengerWithFees(feeService);

        ICctpExtensionV2.SponsoredQuotedDepositForBurnData memory dep =
            _buildQuotedDepositData(1000, new bytes(0), abi.encode("signed quote"));
        bytes32 authNonce = _deriveQuotedAuthNonce(depositor, 1050, 0, type(uint256).max, dep);
        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom memory auth = _buildAuthData(depositor, 1050, authNonce);

        mockToken.mint(depositor, 1050);

        // Mock with one recognized (PRE_FINALITY) and one unrecognized (RELAY) item
        address mockFeeManager = makeAddr("feeManager");
        vm.mockCall(feeService, abi.encodeWithSignature("feeManager()"), abi.encode(mockFeeManager));

        IFeeManager.QuoteItem[] memory items = new IFeeManager.QuoteItem[](2);
        items[0] = IFeeManager.QuoteItem("PRE_FINALITY", bytes32(0), 25);
        items[1] = IFeeManager.QuoteItem("RELAY", bytes32(0), 25);
        IFeeManager.Quote memory quote =
            IFeeManager.Quote({items: items, expiry: 0, feeToken: address(mockToken), nonce: 0, signature: ""});
        vm.mockCall(mockFeeManager, abi.encodeWithSignature("decodeQuote(bytes)"), abi.encode(quote));

        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[] memory authArr =
            new ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[](1);
        authArr[0] = auth;
        ICctpExtensionV2.SponsoredQuotedDepositForBurnData[] memory depositArr =
            new ICctpExtensionV2.SponsoredQuotedDepositForBurnData[](1);
        depositArr[0] = dep;

        vm.prank(caller);
        vm.expectRevert(CctpExtensionV2.UnrecognizedQuoteItemType.selector);
        extension.batchSponsorQuotedDepositForBurn(authArr, depositArr);
    }

    function test_quotedDeposit_revertsOnDuplicateForwardItems() public {
        address feeService = makeAddr("feeService");
        vm.prank(owner);
        extension.setTokenMessengerWithFees(feeService);

        ICctpExtensionV2.SponsoredQuotedDepositForBurnData memory dep =
            _buildQuotedDepositData(1000, new bytes(0), abi.encode("signed quote"));
        bytes32 authNonce = _deriveQuotedAuthNonce(depositor, 1050, 0, type(uint256).max, dep);
        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom memory auth = _buildAuthData(depositor, 1050, authNonce);

        mockToken.mint(depositor, 1050);

        // Mock with two FORWARD items (duplicate)
        address mockFeeManager = makeAddr("feeManager");
        vm.mockCall(feeService, abi.encodeWithSignature("feeManager()"), abi.encode(mockFeeManager));

        IFeeManager.QuoteItem[] memory items = new IFeeManager.QuoteItem[](2);
        items[0] = IFeeManager.QuoteItem("FORWARD", bytes32(0), 25);
        items[1] = IFeeManager.QuoteItem("FORWARD", bytes32(0), 25);
        IFeeManager.Quote memory quote =
            IFeeManager.Quote({items: items, expiry: 0, feeToken: address(mockToken), nonce: 0, signature: ""});
        vm.mockCall(mockFeeManager, abi.encodeWithSignature("decodeQuote(bytes)"), abi.encode(quote));

        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[] memory authArr =
            new ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[](1);
        authArr[0] = auth;
        ICctpExtensionV2.SponsoredQuotedDepositForBurnData[] memory depositArr =
            new ICctpExtensionV2.SponsoredQuotedDepositForBurnData[](1);
        depositArr[0] = dep;

        vm.prank(caller);
        vm.expectRevert(CctpExtensionV2.DuplicateQuoteItemType.selector);
        extension.batchSponsorQuotedDepositForBurn(authArr, depositArr);
    }

    function test_quotedDeposit_revertsOnDuplicatePreFinalityItems() public {
        address feeService = makeAddr("feeService");
        vm.prank(owner);
        extension.setTokenMessengerWithFees(feeService);

        ICctpExtensionV2.SponsoredQuotedDepositForBurnData memory dep =
            _buildQuotedDepositData(1000, new bytes(0), abi.encode("signed quote"));
        bytes32 authNonce = _deriveQuotedAuthNonce(depositor, 1050, 0, type(uint256).max, dep);
        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom memory auth = _buildAuthData(depositor, 1050, authNonce);

        mockToken.mint(depositor, 1050);

        // Mock with two PRE_FINALITY items (duplicate)
        address mockFeeManager = makeAddr("feeManager");
        vm.mockCall(feeService, abi.encodeWithSignature("feeManager()"), abi.encode(mockFeeManager));

        IFeeManager.QuoteItem[] memory items = new IFeeManager.QuoteItem[](2);
        items[0] = IFeeManager.QuoteItem("PRE_FINALITY", bytes32(0), 25);
        items[1] = IFeeManager.QuoteItem("PRE_FINALITY", bytes32(0), 25);
        IFeeManager.Quote memory quote =
            IFeeManager.Quote({items: items, expiry: 0, feeToken: address(mockToken), nonce: 0, signature: ""});
        vm.mockCall(mockFeeManager, abi.encodeWithSignature("decodeQuote(bytes)"), abi.encode(quote));

        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[] memory authArr =
            new ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[](1);
        authArr[0] = auth;
        ICctpExtensionV2.SponsoredQuotedDepositForBurnData[] memory depositArr =
            new ICctpExtensionV2.SponsoredQuotedDepositForBurnData[](1);
        depositArr[0] = dep;

        vm.prank(caller);
        vm.expectRevert(CctpExtensionV2.DuplicateQuoteItemType.selector);
        extension.batchSponsorQuotedDepositForBurn(authArr, depositArr);
    }

    // ========================= Mode B Entry Point Validation Parity Tests =========================

    function test_batchSponsorQuotedDepositForBurn_revertsWhenBatchEmpty() public {
        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[] memory authArr =
            new ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[](0);
        ICctpExtensionV2.SponsoredQuotedDepositForBurnData[] memory depositArr =
            new ICctpExtensionV2.SponsoredQuotedDepositForBurnData[](0);

        vm.prank(caller);
        vm.expectRevert(CctpExtensionV2.EmptyBatch.selector);
        extension.batchSponsorQuotedDepositForBurn(authArr, depositArr);
    }

    function test_batchSponsorQuotedDepositForBurn_revertsWhenArrayLengthMismatch() public {
        ICctpExtensionV2.SponsoredQuotedDepositForBurnData memory dep =
            _buildQuotedDepositData(1000, new bytes(0), abi.encode("signed quote"));
        bytes32 authNonce1 = _deriveQuotedAuthNonce(depositor, 1000, 0, type(uint256).max, dep);
        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom memory auth1 = _buildAuthData(depositor, 1000, authNonce1);
        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom memory auth2 =
            _buildAuthData(depositor, 2000, bytes32(uint256(0x1234)));

        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[] memory authArr =
            new ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[](2);
        authArr[0] = auth1;
        authArr[1] = auth2;
        ICctpExtensionV2.SponsoredQuotedDepositForBurnData[] memory depositArr =
            new ICctpExtensionV2.SponsoredQuotedDepositForBurnData[](1);
        depositArr[0] = dep;

        vm.prank(caller);
        vm.expectRevert(CctpExtensionV2.ArrayLengthMismatch.selector);
        extension.batchSponsorQuotedDepositForBurn(authArr, depositArr);
    }

    function test_batchSponsorQuotedDepositForBurn_revertsWhenDepositAmountIsZero() public {
        ICctpExtensionV2.SponsoredQuotedDepositForBurnData memory dep =
            _buildQuotedDepositData(0, new bytes(0), abi.encode("signed quote"));
        bytes32 authNonce = _deriveQuotedAuthNonce(depositor, 1000, 0, type(uint256).max, dep);
        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom memory auth = _buildAuthData(depositor, 1000, authNonce);

        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[] memory authArr =
            new ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[](1);
        authArr[0] = auth;
        ICctpExtensionV2.SponsoredQuotedDepositForBurnData[] memory depositArr =
            new ICctpExtensionV2.SponsoredQuotedDepositForBurnData[](1);
        depositArr[0] = dep;

        vm.prank(caller);
        vm.expectRevert(CctpExtensionV2.ZeroAmount.selector);
        extension.batchSponsorQuotedDepositForBurn(authArr, depositArr);
    }

    function test_batchSponsorQuotedDepositForBurn_revertsWhenMintRecipientZero() public {
        ICctpExtensionV2.SponsoredQuotedDepositForBurnData memory dep = ICctpExtensionV2
            .SponsoredQuotedDepositForBurnData({
            amount: 1000,
            destinationDomain: DOMAIN_HYPEREVM,
            mintRecipient: bytes32(0), // zero
            destinationCaller: bytes32(uint256(uint160(destinationCallerRaw))),
            signedQuote: abi.encode("signed quote"),
            hookData: new bytes(0)
        });
        bytes32 authNonce = _deriveQuotedAuthNonce(depositor, 1000, 0, type(uint256).max, dep);
        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom memory auth = _buildAuthData(depositor, 1000, authNonce);

        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[] memory authArr =
            new ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[](1);
        authArr[0] = auth;
        ICctpExtensionV2.SponsoredQuotedDepositForBurnData[] memory depositArr =
            new ICctpExtensionV2.SponsoredQuotedDepositForBurnData[](1);
        depositArr[0] = dep;

        vm.prank(caller);
        vm.expectRevert(CctpExtensionV2.ZeroMintRecipient.selector);
        extension.batchSponsorQuotedDepositForBurn(authArr, depositArr);
    }

    function test_batchSponsorQuotedDepositForBurn_revertsOnAuthNonceMismatch() public {
        ICctpExtensionV2.SponsoredQuotedDepositForBurnData memory dep =
            _buildQuotedDepositData(1000, new bytes(0), abi.encode("signed quote"));

        // Fabricate a wrong nonce
        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[] memory authArr =
            new ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[](1);
        authArr[0] = _buildAuthData(depositor, 1000, bytes32(uint256(0xDEAD)));
        ICctpExtensionV2.SponsoredQuotedDepositForBurnData[] memory depositArr =
            new ICctpExtensionV2.SponsoredQuotedDepositForBurnData[](1);
        depositArr[0] = dep;

        vm.prank(caller);
        vm.expectRevert(CctpExtensionV2.AuthNonceMismatch.selector);
        extension.batchSponsorQuotedDepositForBurn(authArr, depositArr);
    }

    function test_batchSponsorQuotedDepositForBurn_pauseBlocksDeposits() public {
        (
            ,
            ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom memory auth,
            ICctpExtensionV2.SponsoredQuotedDepositForBurnData memory dep
        ) = _setupModeBWithFees(1050, 1000, 50, 0);

        vm.prank(pauser);
        extension.pause();
        assertTrue(extension.paused());

        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[] memory authArr =
            new ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[](1);
        authArr[0] = auth;
        ICctpExtensionV2.SponsoredQuotedDepositForBurnData[] memory depositArr =
            new ICctpExtensionV2.SponsoredQuotedDepositForBurnData[](1);
        depositArr[0] = dep;

        vm.prank(caller);
        vm.expectRevert(); // EnforcedPause()
        extension.batchSponsorQuotedDepositForBurn(authArr, depositArr);
    }

    // ========================= Mode B Nonce Binding Security Tests =========================

    function test_batchSponsorQuotedDepositForBurn_nonceBindingPreventsDestinationTampering() public {
        address feeService = makeAddr("feeService");
        vm.prank(owner);
        extension.setTokenMessengerWithFees(feeService);

        // Build correct pair
        ICctpExtensionV2.SponsoredQuotedDepositForBurnData memory dep =
            _buildQuotedDepositData(1000, new bytes(0), abi.encode("signed quote"));
        bytes32 authNonce = _deriveQuotedAuthNonce(depositor, 1000, 0, type(uint256).max, dep);
        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom memory auth = _buildAuthData(depositor, 1000, authNonce);

        // Tamper: change destination domain
        dep.destinationDomain = DOMAIN_ARBITRUM;

        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[] memory authArr =
            new ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[](1);
        authArr[0] = auth;
        ICctpExtensionV2.SponsoredQuotedDepositForBurnData[] memory depositArr =
            new ICctpExtensionV2.SponsoredQuotedDepositForBurnData[](1);
        depositArr[0] = dep;

        vm.prank(caller);
        vm.expectRevert(CctpExtensionV2.AuthNonceMismatch.selector);
        extension.batchSponsorQuotedDepositForBurn(authArr, depositArr);
    }

    function test_batchSponsorQuotedDepositForBurn_nonceBindingPreventsMintRecipientTampering() public {
        address feeService = makeAddr("feeService");
        vm.prank(owner);
        extension.setTokenMessengerWithFees(feeService);

        // Build correct pair
        ICctpExtensionV2.SponsoredQuotedDepositForBurnData memory dep =
            _buildQuotedDepositData(1000, new bytes(0), abi.encode("signed quote"));
        bytes32 authNonce = _deriveQuotedAuthNonce(depositor, 1000, 0, type(uint256).max, dep);
        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom memory auth = _buildAuthData(depositor, 1000, authNonce);

        // Tamper: change mint recipient
        dep.mintRecipient = bytes32(uint256(uint160(makeAddr("attacker"))));

        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[] memory authArr =
            new ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[](1);
        authArr[0] = auth;
        ICctpExtensionV2.SponsoredQuotedDepositForBurnData[] memory depositArr =
            new ICctpExtensionV2.SponsoredQuotedDepositForBurnData[](1);
        depositArr[0] = dep;

        vm.prank(caller);
        vm.expectRevert(CctpExtensionV2.AuthNonceMismatch.selector);
        extension.batchSponsorQuotedDepositForBurn(authArr, depositArr);
    }

    function test_batchSponsorQuotedDepositForBurn_nonceBindingPreventsSignedQuoteTampering() public {
        address feeService = makeAddr("feeService");
        vm.prank(owner);
        extension.setTokenMessengerWithFees(feeService);

        // Build correct pair with one quote
        ICctpExtensionV2.SponsoredQuotedDepositForBurnData memory dep =
            _buildQuotedDepositData(1000, new bytes(0), abi.encode("original quote"));
        bytes32 authNonce = _deriveQuotedAuthNonce(depositor, 1000, 0, type(uint256).max, dep);
        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom memory auth = _buildAuthData(depositor, 1000, authNonce);

        // Tamper: swap in a different signed quote
        dep.signedQuote = abi.encode("tampered quote");

        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[] memory authArr =
            new ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[](1);
        authArr[0] = auth;
        ICctpExtensionV2.SponsoredQuotedDepositForBurnData[] memory depositArr =
            new ICctpExtensionV2.SponsoredQuotedDepositForBurnData[](1);
        depositArr[0] = dep;

        vm.prank(caller);
        vm.expectRevert(CctpExtensionV2.AuthNonceMismatch.selector);
        extension.batchSponsorQuotedDepositForBurn(authArr, depositArr);
    }

    // ========================= Mode B Edge Case Parity Tests =========================

    function test_batchSponsorQuotedDepositForBurn_skipsWhenBalanceZero() public {
        address feeService = makeAddr("feeService");
        vm.prank(owner);
        extension.setTokenMessengerWithFees(feeService);

        ICctpExtensionV2.SponsoredQuotedDepositForBurnData memory dep =
            _buildQuotedDepositData(1000, new bytes(0), abi.encode("signed quote"));
        bytes32 authNonce = _deriveQuotedAuthNonce(depositor, 1050, 0, type(uint256).max, dep);
        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom memory auth = _buildAuthData(depositor, 1050, authNonce);

        // No tokens minted — balance is zero
        _mockFeeServiceValidation(feeService, 50, 0);

        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[] memory authArr =
            new ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[](1);
        authArr[0] = auth;
        ICctpExtensionV2.SponsoredQuotedDepositForBurnData[] memory depositArr =
            new ICctpExtensionV2.SponsoredQuotedDepositForBurnData[](1);
        depositArr[0] = dep;

        vm.expectEmit(true, true, true, true, address(extension));
        emit SponsoredDepositForBurnSkipped(auth.authNonce, depositor);

        vm.prank(caller);
        extension.batchSponsorQuotedDepositForBurn(authArr, depositArr);
    }

    function test_batchSponsorQuotedDepositForBurn_mixOfSuccessAndSkip() public {
        address depositor2 = makeAddr("depositor2");
        address feeService = makeAddr("feeService");
        vm.prank(owner);
        extension.setTokenMessengerWithFees(feeService);

        // Entry 1: depositor — nonce consumed → skip
        ICctpExtensionV2.SponsoredQuotedDepositForBurnData memory dep1 =
            _buildQuotedDepositData(1000, new bytes(0), abi.encode("signed quote"));
        bytes32 authNonce1 = _deriveQuotedAuthNonce(depositor, 1050, 0, type(uint256).max, dep1);
        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom memory auth1 = _buildAuthData(depositor, 1050, authNonce1);
        mockToken.mint(depositor, 1050);
        mockToken.setAuthorizationState(depositor, auth1.authNonce, true);

        // Entry 2: depositor2 — succeeds
        ICctpExtensionV2.SponsoredQuotedDepositForBurnData memory dep2 =
            _buildQuotedDepositData(2000, new bytes(0), abi.encode("signed quote"));
        bytes32 authNonce2 = _deriveQuotedAuthNonce(depositor2, 2050, 0, type(uint256).max, dep2);
        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom memory auth2 =
            _buildAuthData(depositor2, 2050, authNonce2);
        mockToken.mint(depositor2, 2050);

        _mockFeeServiceValidation(feeService, 50, 0);

        vm.mockCall(
            feeService,
            abi.encodeWithSignature(
                "depositForBurnWithFees(uint256,uint32,bytes32,address,bytes32,(((string,bytes32,uint256)[],uint256,address,uint256,bytes),address))"
            ),
            abi.encode()
        );

        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[] memory authArr =
            new ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[](2);
        authArr[0] = auth1;
        authArr[1] = auth2;
        ICctpExtensionV2.SponsoredQuotedDepositForBurnData[] memory depositArr =
            new ICctpExtensionV2.SponsoredQuotedDepositForBurnData[](2);
        depositArr[0] = dep1;
        depositArr[1] = dep2;

        // Entry 1 skipped, entry 2 succeeds
        vm.expectEmit(true, true, true, true, address(extension));
        emit SponsoredDepositForBurnSkipped(auth1.authNonce, depositor);
        vm.expectEmit(true, true, true, true, address(extension));
        emit SponsoredDepositForBurn(auth2.authNonce, depositor2, dep2.mintRecipient, dep2.destinationDomain, 2000);

        vm.prank(caller);
        extension.batchSponsorQuotedDepositForBurn(authArr, depositArr);

        // depositor1 tokens unchanged (skipped), depositor2 tokens pulled
        assertEq(mockToken.balanceOf(depositor), 1050);
        assertEq(mockToken.balanceOf(depositor2), 0);
    }

    function test_batchSponsorQuotedDepositForBurn_mixSkipAndRevert() public {
        address depositor2 = makeAddr("depositor2");
        address feeService = makeAddr("feeService");
        vm.prank(owner);
        extension.setTokenMessengerWithFees(feeService);

        // Entry 1: nonce consumed → would be skipped
        ICctpExtensionV2.SponsoredQuotedDepositForBurnData memory dep1 =
            _buildQuotedDepositData(1000, new bytes(0), abi.encode("signed quote"));
        bytes32 authNonce1 = _deriveQuotedAuthNonce(depositor, 1050, 0, type(uint256).max, dep1);
        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom memory auth1 = _buildAuthData(depositor, 1050, authNonce1);
        mockToken.setAuthorizationState(depositor, auth1.authNonce, true);

        // Entry 2: has balance but auth will fail (non-skippable)
        ICctpExtensionV2.SponsoredQuotedDepositForBurnData memory dep2 =
            _buildQuotedDepositData(2000, new bytes(0), abi.encode("signed quote"));
        bytes32 authNonce2 = _deriveQuotedAuthNonce(depositor2, 2050, 0, type(uint256).max, dep2);
        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom memory auth2 =
            _buildAuthData(depositor2, 2050, authNonce2);
        mockToken.mint(depositor2, 2050);

        _mockFeeServiceValidation(feeService, 50, 0);

        // Force auth to revert (non-skippable failure)
        mockToken.setShouldRevertAuth(true);

        ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[] memory authArr =
            new ICctpExtensionV2.ReceiveWithAuthorizationDataWithFrom[](2);
        authArr[0] = auth1;
        authArr[1] = auth2;
        ICctpExtensionV2.SponsoredQuotedDepositForBurnData[] memory depositArr =
            new ICctpExtensionV2.SponsoredQuotedDepositForBurnData[](2);
        depositArr[0] = dep1;
        depositArr[1] = dep2;

        // Batch reverts because second entry hits a non-skippable failure
        vm.prank(caller);
        vm.expectRevert("Authorization failed");
        extension.batchSponsorQuotedDepositForBurn(authArr, depositArr);
    }
}
