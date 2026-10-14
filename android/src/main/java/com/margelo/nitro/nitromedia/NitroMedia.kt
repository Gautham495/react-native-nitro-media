package com.margelo.nitro.nitromedia
  
import com.facebook.proguard.annotations.DoNotStrip

@DoNotStrip
class NitroMedia : HybridNitroMediaSpec() {
  override fun multiply(a: Double, b: Double): Double {
    return a * b
  }
}
