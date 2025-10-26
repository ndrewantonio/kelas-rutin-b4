// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

import {ERC721} from "@openzeppelin/contracts/token/ERC721/ERC721.sol";
import {ERC721Enumerable} from "@openzeppelin/contracts/token/ERC721/extensions/ERC721Enumerable.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

contract GrowYourGardenNFT is ERC721, ERC721Enumerable, Ownable, ReentrancyGuard {
    // =========================
    // ENUM & STRUCT
    // =========================
    enum GrowthStage {
        SEED,
        SPROUT,
        GROWING,
        BLOOMING,
        DEAD
    }

    struct Plant {
        GrowthStage stage;
        uint256 plantedDate;
        uint256 lastWatered;
        uint8 waterLevel;
    }

    // =========================
    // STORAGE
    // =========================
    mapping(uint256 => Plant) public plants;
    uint256 public plantCounter;

    // Game params
    uint256 public constant PLANT_PRICE = 0.001 ether;
    uint256 public constant HARVEST_REWARD = 0.003 ether;
    uint256 public constant STAGE_DURATION = 1 minutes;
    uint256 public constant WATER_DEPLETION_TIME = 30 seconds;
    uint8 public constant WATER_DEPLETION_RATE = 2; // % per interval

    // Stage URIs (SEED, SPROUT, GROWING, BLOOMING, DEAD)
    string[5] private stageURIs;

    // =========================
    // EVENTS
    // =========================
    event PlantSeeded(address indexed owner, uint256 indexed plantId);
    event PlantWatered(uint256 indexed plantId, uint8 newWaterLevel);
    event PlantHarvested(uint256 indexed plantId, address indexed owner, uint256 reward);
    event StageAdvanced(uint256 indexed plantId, GrowthStage newStage);
    event TokenURIUpdated(uint256 indexed plantId, string newURI);

    // --- ERC-4906 metadata refresh events (no import needed) ---
    /// @dev EIP-4906 signals for marketplaces/indexers to refresh tokenURI
    event MetadataUpdate(uint256 _tokenId);
    event BatchMetadataUpdate(uint256 _fromTokenId, uint256 _toTokenId);

    // Custom errors (gas-friendly)
    error NotOwner();
    error NonexistentToken();
    error PlantDead();
    error AlreadyBlooming();
    error InvalidTargetStage();

    // =========================
    // CONSTRUCTOR
    // =========================
    constructor(
        string memory name_,
        string memory symbol_,
        string memory seedURI,
        string memory sproutURI,
        string memory growingURI,
        string memory bloomingURI,
        string memory deadURI
    ) ERC721(name_, symbol_) Ownable(msg.sender) {
        stageURIs[uint256(GrowthStage.SEED)] = seedURI;
        stageURIs[uint256(GrowthStage.SPROUT)] = sproutURI;
        stageURIs[uint256(GrowthStage.GROWING)] = growingURI;
        stageURIs[uint256(GrowthStage.BLOOMING)] = bloomingURI;
        stageURIs[uint256(GrowthStage.DEAD)] = deadURI;
    }

    // internal existence helper
    function _existsToken(uint256 tokenId) internal view returns (bool) {
        return _ownerOf(tokenId) != address(0);
    }

    // =========================
    // MINT / PLANT
    // =========================
    function plantSeed() external payable nonReentrant {
        require(msg.value >= PLANT_PRICE, "Insufficient funds");

        uint256 plantId = ++plantCounter;
        _safeMint(msg.sender, plantId);

        plants[plantId] = Plant({
            stage: GrowthStage.SEED,
            plantedDate: block.timestamp,
            lastWatered: block.timestamp,
            waterLevel: 100
        });

        emit PlantSeeded(msg.sender, plantId);
        emit MetadataUpdate(plantId);
        emit TokenURIUpdated(plantId, stageURIs[uint256(GrowthStage.SEED)]);
    }

    // =========================
    // WATER SYSTEM
    // =========================
    function calculateWaterLevel(uint256 plantId) public view returns (uint8) {
        if (!_existsToken(plantId)) return 0;

        Plant memory plant = plants[plantId];
        if (plant.stage == GrowthStage.DEAD) return 0;

        uint256 timeSinceWatered = block.timestamp - plant.lastWatered;
        uint256 depletionIntervals = timeSinceWatered / WATER_DEPLETION_TIME;
        uint256 waterLost = depletionIntervals * WATER_DEPLETION_RATE;

        if (waterLost >= plant.waterLevel) return 0;
        return uint8(plant.waterLevel - uint8(waterLost));
    }

    function updateWaterLevel(uint256 plantId) internal {
        Plant storage plant = plants[plantId];
        plant.waterLevel = calculateWaterLevel(plantId);
    }

    function waterPlant(uint256 plantId) external {
        if (!_existsToken(plantId)) revert NonexistentToken();
        if (ownerOf(plantId) != msg.sender) revert NotOwner();

        Plant storage plant = plants[plantId];
        if (plant.stage == GrowthStage.DEAD) revert PlantDead();

        plant.waterLevel = 100;
        plant.lastWatered = block.timestamp;

        emit PlantWatered(plantId, 100);

        // may change stage and therefore tokenURI
        updatePlantStage(plantId);
    }

    // =========================
    // STAGE & HARVEST
    // =========================
    /// @notice Auto-advance based on time & water. Also emits ERC-4906 metadata update if stage changed.
    function updatePlantStage(uint256 plantId) public {
        if (!_existsToken(plantId)) revert NonexistentToken();

        Plant storage plant = plants[plantId];
        GrowthStage oldStage = plant.stage;

        // refresh water
        updateWaterLevel(plantId);

        // water empty => DEAD
        if (plant.waterLevel == 0) {
            plant.stage = GrowthStage.DEAD;
        } else {
            // Only advance if not DEAD
            uint256 timeSincePlanted = block.timestamp - plant.plantedDate;

            if (timeSincePlanted >= 3 * STAGE_DURATION) {
                plant.stage = GrowthStage.BLOOMING;
            } else if (timeSincePlanted >= 2 * STAGE_DURATION) {
                plant.stage = GrowthStage.GROWING;
            } else if (timeSincePlanted >= 1 * STAGE_DURATION) {
                plant.stage = GrowthStage.SPROUT;
            } else {
                plant.stage = GrowthStage.SEED;
            }
        }

        if (plant.stage != oldStage) {
            emit StageAdvanced(plantId, plant.stage);
            emit MetadataUpdate(plantId); // ERC-4906
            emit TokenURIUpdated(plantId, stageURIs[uint256(plant.stage)]);
        }
    }

    /// @notice Manually grow a plant to a target stage (SEED/SPROUT/GROWING/BLOOMING).
    /// Cannot set to DEAD via this function. Owner of token (or contract owner) only.
    function growPlant(uint256 plantId, GrowthStage target) external {
        if (!_existsToken(plantId)) revert NonexistentToken();
        if (ownerOf(plantId) != msg.sender && msg.sender != owner()) revert NotOwner();

        Plant storage plant = plants[plantId];
        if (plant.stage == GrowthStage.DEAD) revert PlantDead();

        uint256 cur = uint256(plant.stage);
        uint256 tgt = uint256(target);

        // target must be >= current and <= BLOOMING (no skipping to DEAD here)
        if (tgt < cur || target > GrowthStage.BLOOMING) revert InvalidTargetStage();

        if (tgt == cur) {
            // nothing to do
            return;
        }

        plant.stage = target;

        // optional: when growing manually, reset lastWatered to now (keeps it alive)
        plant.lastWatered = block.timestamp;

        emit StageAdvanced(plantId, plant.stage);
        emit MetadataUpdate(plantId); // ERC-4906
        emit TokenURIUpdated(plantId, stageURIs[uint256(plant.stage)]);
    }

    function harvestPlant(uint256 plantId) external nonReentrant {
        if (!_existsToken(plantId)) revert NonexistentToken();
        if (ownerOf(plantId) != msg.sender) revert NotOwner();

        Plant storage plant = plants[plantId];

        // Sync before checks
        updatePlantStage(plantId);
        if (plant.stage != GrowthStage.BLOOMING) revert AlreadyBlooming(); // reuse error name as guard

        emit PlantHarvested(plantId, msg.sender, HARVEST_REWARD);

        (bool ok, ) = msg.sender.call{value: HARVEST_REWARD}("");
        require(ok, "Reward transfer failed");

        _burn(plantId);
        delete plants[plantId];
        // metadata no longer exists after burn; no ERC-4906 emission needed
    }

    // =========================
    // METADATA (dynamic by stage)
    // =========================
    function tokenURI(uint256 tokenId)
        public
        view
        override(ERC721)
        returns (string memory)
    {
        if (!_existsToken(tokenId)) revert NonexistentToken();
        return stageURIs[uint256(plants[tokenId].stage)];
    }

    /// Admin: update all stage URIs (including DEAD)
    function setStageURIs(
        string calldata seedURI,
        string calldata sproutURI,
        string calldata growingURI,
        string calldata bloomingURI,
        string calldata deadURI
    ) external onlyOwner {
        stageURIs[uint256(GrowthStage.SEED)] = seedURI;
        stageURIs[uint256(GrowthStage.SPROUT)] = sproutURI;
        stageURIs[uint256(GrowthStage.GROWING)] = growingURI;
        stageURIs[uint256(GrowthStage.BLOOMING)] = bloomingURI;
        stageURIs[uint256(GrowthStage.DEAD)] = deadURI;

        // optional: signal a global refresh window to indexers
        if (plantCounter > 0) {
            emit BatchMetadataUpdate(1, plantCounter);
        }
    }

    // =========================
    // VIEW HELPERS
    // =========================
    function getPlant(uint256 plantId) external view returns (Plant memory p) {
        if (!_existsToken(plantId)) revert NonexistentToken();
        p = plants[plantId];
        if (p.stage != GrowthStage.DEAD) {
            p.waterLevel = calculateWaterLevel(plantId);
        } else {
            p.waterLevel = 0;
        }
    }

    function getUserPlants(address user) external view returns (uint256[] memory) {
        uint256 bal = balanceOf(user);
        uint256[] memory ids = new uint256[](bal);
        for (uint256 i = 0; i < bal; i++) ids[i] = tokenOfOwnerByIndex(user, i);
        return ids;
    }

    // =========================
    // ADMIN / ECONOMY
    // =========================
    function withdraw() external onlyOwner nonReentrant {
        (bool success, ) = owner().call{value: address(this).balance}("");
        require(success, "Withdraw failed");
    }

    receive() external payable {}

    // =========================
    // INTERNAL OVERRIDES
    // =========================
    function _update(address to, uint256 tokenId, address auth)
        internal
        override(ERC721, ERC721Enumerable)
        returns (address)
    {
        return super._update(to, tokenId, auth);
    }

    function _increaseBalance(address account, uint128 value)
        internal
        override(ERC721, ERC721Enumerable)
    {
        super._increaseBalance(account, value);
    }

    function supportsInterface(bytes4 interfaceId)
        public
        view
        override(ERC721, ERC721Enumerable)
        returns (bool)
    {
        // 0x49064906 = ERC-4906 interface id
        return interfaceId == 0x49064906 || super.supportsInterface(interfaceId);
    }
}