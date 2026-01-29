/**
 * Hardhat config — Base Mainnet
 */
require("@nomicfoundation/hardhat-toolbox");
require("dotenv").config();

/** @type import('hardhat/config').HardhatUserConfig */
module.exports = {
  solidity: "0.8.19",

  networks: {
    base: {
      url: "https://mainnet.base.org",
      chainId: 8453,
      accounts: process.env.PRIVATE_KEY
        ? [process.env.PRIVATE_KEY]
        : [],
    },
  },

  etherscan: {
    apiKey: {
      base: process.env.BASESCAN_API_KEY,
    },
  },

  paths: {
    sources: "contracts",
    tests: "test",
    scripts: "scripts",
  },
};
