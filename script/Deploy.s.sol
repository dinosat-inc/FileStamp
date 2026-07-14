// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

import {Script, console} from "forge-std/Script.sol";
import {FileStamp} from "../src/FileStamp.sol";

// Deploys FileStamp and checks the fresh registry reads empty.
// The signer (Ledger) is the deployer; there are no constructor args and no owner.
contract Deploy is Script {
    function run() external returns (FileStamp fileStamp) {
        vm.startBroadcast();
        fileStamp = new FileStamp();
        vm.stopBroadcast();

        require(address(fileStamp).code.length > 0, "Deploy: no code at address");

        bytes32 probe = keccak256("filestamp deploy probe");
        (address creator, uint96 timestamp) = fileStamp.verify(probe);
        require(creator == address(0) && timestamp == 0, "Deploy: registry must start empty");

        (bool exists,) = fileStamp.commitments(probe);
        require(!exists, "Deploy: commitments must start empty");

        console.log("FileStamp deployed at:", address(fileStamp));
        console.log("Deployer:", msg.sender);
    }
}
