const { expect } = require("chai");
const { ethers } = require("hardhat");

describe("HelloWorld", function () {
  it("returns default message", async function () {
    const Hello = await ethers.getContractFactory("HelloWorld");
    const hello = await Hello.deploy();
    await hello.deployed();
    expect(await hello.message()).to.equal("Hello, Hardhat!");
  });
});
