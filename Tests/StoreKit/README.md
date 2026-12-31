# ConnectUI StoreKit checks

Use XcodeGen to generate the isolated iOS test project. Run from the repository root inside a full simulator lease. The test bundle compiles the production purchase model directly. Its local StoreKit catalog is not linked to the app scheme.

```sh
xcodegen generate --spec Tests/StoreKit/project.yml
ci-xcodebuild -project Tests/StoreKit/ConnectShop.xcodeproj -scheme ShopTests \
  "-DVTSimulatorSetLocation=$SIMLOCK_IOS_DEVICE_SET" \
  -destination "platform=iOS Simulator,id=$CI_SIM_UDID" \
  -parallel-testing-enabled NO test
```

The fixtures contain public product identifiers and sample US prices. No App Store Connect key or real purchase is required. Tests cover the one-account policy, a revocation before save, cancellation, repeated consumable purchases, deferred approval, restore, refunds, duplicate delivery and local persistence failures. TestFlight sandbox and production transactions require separate verification.

The host uses the app Info.plist to include finished consumables in StoreKit history. Tests also cover build 53 migration, all three tiers, restoration with an empty ledger and rescanning after a refund. History is for display only and must never be used to deliver consumable benefits.
