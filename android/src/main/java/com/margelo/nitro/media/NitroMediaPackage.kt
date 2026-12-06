package com.margelo.nitro.media

import com.facebook.react.BaseReactPackage
import com.facebook.react.bridge.NativeModule
import com.facebook.react.bridge.ReactApplicationContext
import com.facebook.react.module.model.ReactModuleInfoProvider

/**
 * Exists so React Native autolinking instantiates something from this
 * library, which in turn loads libNitroMedia.so and registers the
 * HybridObjects. It exposes no classic native modules.
 */
class NitroMediaPackage : BaseReactPackage() {
    override fun getModule(name: String, reactContext: ReactApplicationContext): NativeModule? {
        return null
    }

    override fun getReactModuleInfoProvider(): ReactModuleInfoProvider {
        return ReactModuleInfoProvider { HashMap() }
    }

    companion object {
        init {
            NitroMediaOnLoad.initializeNative()
        }
    }
}
