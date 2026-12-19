import Cocoa
import SwiftUI
import Combine
import IOKit
import IOKit.ps
import CoreAudio
import AudioToolbox
import Accelerate
import Carbon
import UniformTypeIdentifiers
import Network
import CoreLocation
import CoreWLAN
import DiskArbitration
import SystemConfiguration
import Vision

/// iPhone-style waveform: six thin rounded bars that grow from the centre, tinted with the album
/// artwork's colour. When Island may hear system audio they follow the music (WaveformDriver);
/// otherwise they loop an uneven idle rhythm in Core Animation.
struct MusicBars: NSViewRepresentable {
    var colors: [NSColor]

    // Six bars as wide and as far apart as macOS's Now Playing bars (measured on screen): 1.75 pt
    // wide, 1.1 pt apart (16 pt across), up to 16 pt tall like theirs, bass on the left.
    static let count = 6
    private static let barWidth: CGFloat = 1.75
    private static let gap: CGFloat = 1.1
    static let height: CGFloat = 16
    private static var width: CGFloat { CGFloat(count) * barWidth + CGFloat(count - 1) * gap }

    // Idle motion (Live Music Bars off): a recording of the real live bars from a song (about
    // 16 s at ~23 readings/s, end blended into the start so it loops seamlessly), played back
    // exactly as it moved. Real music motion, just not the song that's playing.
    static let patterns: [[Double]] = [
        [0.54, 0.46, 0.39, 0.31, 0.26, 0.92, 0.92, 0.78, 0.50, 0.32, 0.26, 0.22, 0.78, 0.69, 0.55, 0.45, 0.38, 0.32, 0.25, 0.91, 0.92, 0.80, 0.51, 0.32, 0.25, 0.22, 0.77, 0.70, 0.53, 0.44, 0.39, 0.33, 0.25, 0.91, 0.92, 0.82, 0.52, 0.32, 0.25, 0.22, 0.73, 0.65, 0.51, 0.44, 0.40, 0.34, 0.27, 0.91, 0.92, 0.86, 0.50, 0.33, 0.28, 0.25, 0.32, 0.67, 0.53, 0.46, 0.41, 0.36, 0.32, 0.90, 0.92, 0.85, 0.52, 0.32, 0.28, 0.25, 0.22, 0.74, 0.58, 0.49, 0.43, 0.38, 0.33, 0.89, 0.92, 0.87, 0.54, 0.33, 0.28, 0.25, 0.23, 0.72, 0.56, 0.47, 0.42, 0.37, 0.32, 0.88, 0.92, 0.88, 0.56, 0.33, 0.27, 0.26, 0.23, 0.70, 0.54, 0.47, 0.44, 0.37, 0.34, 0.88, 0.92, 0.81, 0.58, 0.36, 0.28, 0.25, 0.22, 0.76, 0.59, 0.48, 0.44, 0.38, 0.34, 0.85, 0.92, 0.83, 0.60, 0.38, 0.29, 0.26, 0.22, 0.77, 0.60, 0.49, 0.43, 0.37, 0.32, 0.80, 0.92, 0.85, 0.61, 0.38, 0.28, 0.25, 0.22, 0.81, 0.59, 0.50, 0.43, 0.40, 0.33, 0.78, 0.92, 0.86, 0.62, 0.38, 0.29, 0.25, 0.22, 0.84, 0.60, 0.51, 0.43, 0.39, 0.33, 0.32, 0.62, 0.89, 0.77, 0.89, 0.81, 0.89, 0.69, 0.82, 0.82, 0.61, 0.61, 0.73, 0.67, 0.67, 0.72, 0.55, 0.70, 0.52, 0.50, 0.52, 0.57, 0.42, 0.47, 0.47, 0.73, 0.59, 0.48, 0.49, 0.45, 0.53, 0.61, 0.55, 0.52, 0.40, 0.65, 0.47, 0.41, 0.47, 0.40, 0.39, 0.35, 0.40, 0.38, 0.37, 0.34, 0.29, 0.37, 0.43, 0.30, 0.34, 0.31, 0.32, 0.28, 0.25, 0.45, 0.39, 0.72, 0.55, 0.40, 0.35, 0.35, 0.44, 0.49, 0.46, 0.40, 0.38, 0.31, 0.31, 0.28, 0.24, 0.22, 0.23, 0.25, 0.25, 0.26, 0.31, 0.32, 0.36, 0.41, 0.40, 0.43, 0.42, 0.40, 0.39, 0.38, 0.37, 0.36, 0.36, 0.34, 0.30, 0.26, 0.23, 0.22, 0.21, 0.20, 0.20, 0.20, 0.22, 0.22, 0.26, 0.30, 0.37, 0.45, 0.48, 0.46, 0.43, 0.41, 0.39, 0.34, 0.34, 0.35, 0.32, 0.55, 0.45, 0.86, 0.76, 0.76, 0.67, 0.60, 0.67, 0.59, 0.53, 0.49, 0.49, 0.50, 0.54, 0.58, 0.58, 0.55, 0.50, 0.49, 0.51, 0.49, 0.53, 0.45, 0.40, 0.43, 0.46, 0.44, 0.57, 0.54, 0.49, 0.54, 0.59, 0.58, 0.61, 0.68, 0.60, 0.62, 0.66, 0.67, 0.71, 0.75, 0.76, 0.85, 0.84, 0.80, 0.82, 0.81, 0.86, 0.84, 0.92, 0.92, 0.91, 0.88, 0.79, 0.70, 0.57, 0.86, 0.87, 0.71, 0.51, 0.45, 0.49, 0.69, 0.77, 0.90, 0.80, 0.57, 0.56, 0.43, 0.39, 0.50, 0.47, 0.40, 0.65, 0.70, 0.69, 0.58, 0.58, 0.50, 0.45, 0.77, 0.71, 0.62, 0.55, 0.48, 0.40, 0.31, 0.91, 0.54],
        [0.59, 0.51, 0.43, 0.42, 0.80, 0.67, 0.47, 0.41, 0.34, 0.33, 0.30, 0.29, 0.55, 0.48, 0.43, 0.39, 0.37, 0.36, 0.59, 0.66, 0.37, 0.27, 0.25, 0.28, 0.31, 0.28, 0.65, 0.58, 0.50, 0.41, 0.35, 0.30, 0.35, 0.70, 0.40, 0.30, 0.27, 0.26, 0.26, 0.28, 0.49, 0.43, 0.76, 0.74, 0.63, 0.51, 0.41, 0.74, 0.48, 0.37, 0.36, 0.37, 0.41, 0.42, 0.74, 0.56, 0.45, 0.44, 0.55, 0.49, 0.45, 0.75, 0.45, 0.38, 0.34, 0.35, 0.35, 0.40, 0.48, 0.42, 0.43, 0.45, 0.50, 0.45, 0.45, 0.79, 0.48, 0.40, 0.36, 0.37, 0.48, 0.53, 0.58, 0.57, 0.54, 0.58, 0.58, 0.60, 0.61, 0.83, 0.62, 0.55, 0.54, 0.54, 0.60, 0.60, 0.54, 0.69, 0.59, 0.60, 0.57, 0.58, 0.53, 0.84, 0.56, 0.51, 0.51, 0.46, 0.45, 0.46, 0.68, 0.60, 0.54, 0.47, 0.43, 0.44, 0.50, 0.83, 0.48, 0.35, 0.28, 0.26, 0.26, 0.32, 0.50, 0.71, 0.56, 0.51, 0.46, 0.42, 0.35, 0.89, 0.49, 0.36, 0.30, 0.30, 0.30, 0.32, 0.64, 0.55, 0.45, 0.45, 0.45, 0.44, 0.43, 0.89, 0.51, 0.33, 0.27, 0.29, 0.30, 0.34, 0.44, 0.50, 0.50, 0.47, 0.45, 0.51, 0.56, 0.85, 0.86, 0.73, 0.62, 0.71, 0.55, 0.47, 0.47, 0.68, 0.67, 0.58, 0.53, 0.50, 0.50, 0.63, 0.59, 0.66, 0.64, 0.53, 0.53, 0.49, 0.45, 0.49, 0.51, 0.53, 0.59, 0.65, 0.67, 0.58, 0.71, 0.64, 0.73, 0.70, 0.63, 0.59, 0.63, 0.76, 0.75, 0.77, 0.75, 0.81, 0.64, 0.58, 0.80, 0.87, 0.74, 0.63, 0.57, 0.53, 0.81, 0.91, 0.90, 0.75, 0.69, 0.66, 0.59, 0.80, 0.92, 0.86, 0.72, 0.73, 0.71, 0.71, 0.87, 0.81, 0.76, 0.67, 0.62, 0.60, 0.65, 0.80, 0.77, 0.77, 0.88, 0.85, 0.71, 0.69, 0.76, 0.77, 0.73, 0.74, 0.64, 0.76, 0.68, 0.71, 0.63, 0.62, 0.65, 0.74, 0.73, 0.74, 0.74, 0.67, 0.61, 0.64, 0.65, 0.63, 0.60, 0.58, 0.57, 0.67, 0.64, 0.78, 0.70, 0.74, 0.69, 0.92, 0.85, 0.85, 0.91, 0.87, 0.80, 0.62, 0.67, 0.74, 0.73, 0.76, 0.86, 0.83, 0.75, 0.91, 0.89, 0.79, 0.68, 0.66, 0.57, 0.64, 0.70, 0.78, 0.70, 0.60, 0.56, 0.61, 0.60, 0.61, 0.66, 0.68, 0.65, 0.67, 0.75, 0.67, 0.77, 0.75, 0.69, 0.66, 0.62, 0.75, 0.69, 0.76, 0.85, 0.71, 0.88, 0.74, 0.63, 0.57, 0.69, 0.86, 0.83, 0.71, 0.66, 0.69, 0.64, 0.82, 0.88, 0.76, 0.67, 0.63, 0.65, 0.70, 0.82, 0.81, 0.89, 0.78, 0.81, 0.69, 0.63, 0.82, 0.84, 0.75, 0.64, 0.76, 0.73, 0.69, 0.77, 0.64, 0.82, 0.75, 0.60, 0.63, 0.54, 0.61, 0.51, 0.50, 0.64, 0.58, 0.54, 0.48, 0.43, 0.39, 0.60, 0.66, 0.59],
        [0.69, 0.66, 0.64, 0.70, 0.81, 0.65, 0.71, 0.68, 0.60, 0.52, 0.50, 0.53, 0.68, 0.60, 0.51, 0.41, 0.49, 0.47, 0.73, 0.52, 0.44, 0.45, 0.41, 0.42, 0.48, 0.49, 0.63, 0.54, 0.65, 0.66, 0.58, 0.57, 0.76, 0.57, 0.47, 0.41, 0.41, 0.39, 0.44, 0.42, 0.89, 0.86, 0.78, 0.92, 0.92, 0.89, 0.83, 0.85, 0.83, 0.86, 0.85, 0.83, 0.79, 0.88, 0.89, 0.80, 0.80, 0.75, 0.74, 0.71, 0.76, 0.82, 0.79, 0.73, 0.71, 0.75, 0.77, 0.71, 0.83, 0.89, 0.86, 0.80, 0.82, 0.80, 0.86, 0.84, 0.70, 0.73, 0.74, 0.75, 0.70, 0.68, 0.75, 0.80, 0.86, 0.79, 0.75, 0.83, 0.74, 0.72, 0.60, 0.62, 0.69, 0.72, 0.69, 0.81, 0.88, 0.75, 0.72, 0.65, 0.60, 0.65, 0.65, 0.76, 0.79, 0.76, 0.85, 0.84, 0.79, 0.84, 0.91, 0.81, 0.71, 0.82, 0.82, 0.76, 0.72, 0.75, 0.65, 0.65, 0.57, 0.58, 0.61, 0.66, 0.73, 0.76, 0.69, 0.70, 0.67, 0.66, 0.72, 0.71, 0.64, 0.68, 0.60, 0.61, 0.76, 0.80, 0.82, 0.82, 0.70, 0.75, 0.71, 0.60, 0.66, 0.73, 0.59, 0.59, 0.58, 0.53, 0.57, 0.62, 0.90, 0.86, 0.79, 0.71, 0.77, 0.72, 0.59, 0.84, 0.91, 0.91, 0.87, 0.76, 0.85, 0.78, 0.89, 0.89, 0.89, 0.88, 0.80, 0.79, 0.74, 0.87, 0.88, 0.82, 0.78, 0.80, 0.84, 0.83, 0.84, 0.83, 0.74, 0.86, 0.79, 0.72, 0.55, 0.58, 0.58, 0.70, 0.62, 0.55, 0.47, 0.41, 0.70, 0.64, 0.72, 0.65, 0.70, 0.87, 0.79, 0.89, 0.91, 0.87, 0.71, 0.68, 0.71, 0.73, 0.89, 0.85, 0.82, 0.65, 0.66, 0.89, 0.88, 0.90, 0.87, 0.88, 0.92, 0.92, 0.76, 0.83, 0.84, 0.86, 0.84, 0.83, 0.87, 0.79, 0.78, 0.85, 0.86, 0.76, 0.77, 0.66, 0.57, 0.58, 0.54, 0.75, 0.70, 0.68, 0.73, 0.66, 0.71, 0.66, 0.59, 0.62, 0.77, 0.76, 0.58, 0.52, 0.59, 0.65, 0.64, 0.75, 0.82, 0.64, 0.67, 0.58, 0.61, 0.55, 0.65, 0.88, 0.57, 0.39, 0.48, 0.79, 0.66, 0.60, 0.58, 0.54, 0.48, 0.57, 0.91, 0.92, 0.87, 0.90, 0.87, 0.89, 0.89, 0.88, 0.82, 0.87, 0.86, 0.82, 0.86, 0.79, 0.73, 0.90, 0.91, 0.90, 0.78, 0.70, 0.73, 0.78, 0.74, 0.74, 0.72, 0.62, 0.58, 0.62, 0.51, 0.84, 0.76, 0.71, 0.63, 0.60, 0.71, 0.90, 0.84, 0.75, 0.69, 0.71, 0.78, 0.89, 0.91, 0.91, 0.80, 0.64, 0.73, 0.66, 0.65, 0.69, 0.64, 0.60, 0.55, 0.51, 0.79, 0.77, 0.78, 0.79, 0.78, 0.75, 0.69, 0.68, 0.91, 0.90, 0.91, 0.79, 0.89, 0.80, 0.89, 0.85, 0.88, 0.88, 0.79, 0.60, 0.58, 0.61, 0.57, 0.59, 0.54, 0.55, 0.64, 0.58, 0.53, 0.45, 0.50, 0.48, 0.71, 0.52, 0.69],
        [0.80, 0.77, 0.87, 0.78, 0.88, 0.61, 0.46, 0.40, 0.35, 0.34, 0.34, 0.42, 0.46, 0.43, 0.40, 0.42, 0.36, 0.37, 0.78, 0.47, 0.36, 0.30, 0.29, 0.29, 0.34, 0.40, 0.41, 0.39, 0.34, 0.42, 0.38, 0.36, 0.88, 0.67, 0.43, 0.33, 0.31, 0.29, 0.32, 0.35, 0.59, 0.50, 0.43, 0.40, 0.41, 0.41, 0.60, 0.64, 0.55, 0.52, 0.56, 0.51, 0.52, 0.57, 0.81, 0.67, 0.59, 0.64, 0.58, 0.55, 0.74, 0.73, 0.51, 0.47, 0.46, 0.44, 0.46, 0.47, 0.50, 0.48, 0.48, 0.55, 0.50, 0.54, 0.53, 0.66, 0.59, 0.64, 0.65, 0.57, 0.43, 0.39, 0.78, 0.78, 0.73, 0.67, 0.70, 0.58, 0.69, 0.73, 0.63, 0.52, 0.45, 0.42, 0.39, 0.41, 0.62, 0.74, 0.75, 0.73, 0.74, 0.73, 0.67, 0.78, 0.69, 0.63, 0.58, 0.53, 0.51, 0.51, 0.56, 0.51, 0.50, 0.57, 0.49, 0.48, 0.64, 0.70, 0.48, 0.38, 0.34, 0.34, 0.30, 0.37, 0.48, 0.44, 0.46, 0.40, 0.37, 0.40, 0.35, 0.60, 0.41, 0.33, 0.29, 0.32, 0.30, 0.36, 0.47, 0.45, 0.42, 0.41, 0.43, 0.38, 0.39, 0.84, 0.53, 0.36, 0.45, 0.37, 0.33, 0.38, 0.89, 0.91, 0.92, 0.87, 0.89, 0.83, 0.78, 0.90, 0.77, 0.63, 0.62, 0.58, 0.59, 0.59, 0.63, 0.57, 0.60, 0.57, 0.53, 0.55, 0.60, 0.63, 0.63, 0.57, 0.51, 0.54, 0.56, 0.51, 0.65, 0.66, 0.73, 0.66, 0.91, 0.62, 0.47, 0.46, 0.70, 0.77, 0.77, 0.59, 0.45, 0.42, 0.75, 0.92, 0.85, 0.78, 0.86, 0.83, 0.86, 0.90, 0.84, 0.75, 0.77, 0.70, 0.92, 0.80, 0.83, 0.86, 0.91, 0.88, 0.88, 0.81, 0.81, 0.76, 0.80, 0.77, 0.81, 0.74, 0.72, 0.78, 0.90, 0.85, 0.79, 0.74, 0.86, 0.85, 0.83, 0.77, 0.85, 0.86, 0.78, 0.67, 0.56, 0.52, 0.51, 0.69, 0.61, 0.51, 0.51, 0.47, 0.46, 0.46, 0.47, 0.43, 0.36, 0.36, 0.37, 0.40, 0.42, 0.41, 0.40, 0.38, 0.90, 0.60, 0.41, 0.37, 0.42, 0.37, 0.32, 0.71, 0.61, 0.39, 0.38, 0.90, 0.79, 0.70, 0.65, 0.58, 0.64, 0.80, 0.76, 0.65, 0.56, 0.52, 0.51, 0.50, 0.54, 0.61, 0.58, 0.57, 0.56, 0.58, 0.56, 0.60, 0.82, 0.70, 0.61, 0.62, 0.59, 0.71, 0.84, 0.86, 0.85, 0.86, 0.89, 0.79, 0.60, 0.55, 0.72, 0.84, 0.66, 0.58, 0.58, 0.53, 0.61, 0.86, 0.89, 0.83, 0.73, 0.84, 0.85, 0.77, 0.78, 0.82, 0.81, 0.61, 0.83, 0.87, 0.91, 0.90, 0.76, 0.55, 0.48, 0.66, 0.84, 0.76, 0.89, 0.79, 0.74, 0.79, 0.81, 0.72, 0.74, 0.86, 0.84, 0.86, 0.82, 0.82, 0.77, 0.78, 0.81, 0.74, 0.73, 0.59, 0.51, 0.47, 0.44, 0.49, 0.49, 0.48, 0.48, 0.45, 0.42, 0.43, 0.38, 0.38, 0.74, 0.47, 0.80],
        [0.61, 0.57, 0.62, 0.60, 0.88, 0.68, 0.49, 0.39, 0.31, 0.28, 0.42, 0.60, 0.52, 0.49, 0.37, 0.33, 0.26, 0.24, 0.75, 0.46, 0.31, 0.25, 0.28, 0.23, 0.21, 0.41, 0.29, 0.23, 0.21, 0.54, 0.33, 0.24, 0.88, 0.82, 0.48, 0.31, 0.25, 0.22, 0.21, 0.23, 0.35, 0.27, 0.71, 0.75, 0.58, 0.47, 0.50, 0.63, 0.53, 0.54, 0.61, 0.58, 0.63, 0.62, 0.69, 0.50, 0.38, 0.49, 0.35, 0.30, 0.88, 0.86, 0.68, 0.63, 0.63, 0.61, 0.62, 0.57, 0.58, 0.61, 0.62, 0.63, 0.66, 0.70, 0.65, 0.73, 0.60, 0.56, 0.53, 0.53, 0.44, 0.38, 0.91, 0.79, 0.71, 0.77, 0.86, 0.78, 0.80, 0.79, 0.60, 0.55, 0.48, 0.47, 0.44, 0.48, 0.54, 0.78, 0.81, 0.82, 0.78, 0.74, 0.60, 0.61, 0.58, 0.60, 0.58, 0.54, 0.48, 0.46, 0.42, 0.37, 0.33, 0.49, 0.37, 0.31, 0.73, 0.81, 0.53, 0.35, 0.28, 0.25, 0.23, 0.22, 0.35, 0.28, 0.24, 0.22, 0.22, 0.21, 0.20, 0.65, 0.38, 0.27, 0.23, 0.24, 0.22, 0.21, 0.40, 0.29, 0.25, 0.36, 0.41, 0.28, 0.27, 0.92, 0.63, 0.36, 0.32, 0.28, 0.23, 0.22, 0.88, 0.85, 0.92, 0.90, 0.80, 0.74, 0.54, 0.82, 0.76, 0.60, 0.55, 0.53, 0.57, 0.56, 0.58, 0.55, 0.52, 0.52, 0.53, 0.53, 0.53, 0.50, 0.52, 0.49, 0.50, 0.52, 0.49, 0.44, 0.60, 0.54, 0.69, 0.67, 0.64, 0.46, 0.43, 0.92, 0.90, 0.76, 0.69, 0.45, 0.36, 0.32, 0.32, 0.77, 0.77, 0.70, 0.60, 0.59, 0.55, 0.52, 0.52, 0.54, 0.58, 0.51, 0.46, 0.72, 0.71, 0.66, 0.55, 0.50, 0.54, 0.55, 0.50, 0.51, 0.49, 0.42, 0.37, 0.33, 0.43, 0.47, 0.50, 0.49, 0.57, 0.51, 0.52, 0.58, 0.58, 0.62, 0.64, 0.70, 0.54, 0.44, 0.36, 0.30, 0.31, 0.59, 0.57, 0.39, 0.30, 0.26, 0.25, 0.23, 0.22, 0.22, 0.21, 0.21, 0.20, 0.20, 0.20, 0.21, 0.20, 0.20, 0.22, 0.21, 0.20, 0.20, 0.20, 0.20, 0.20, 0.21, 0.20, 0.20, 0.30, 0.92, 0.92, 0.92, 0.73, 0.56, 0.46, 0.47, 0.53, 0.54, 0.54, 0.51, 0.45, 0.57, 0.56, 0.52, 0.50, 0.53, 0.47, 0.52, 0.52, 0.49, 0.56, 0.50, 0.53, 0.61, 0.49, 0.64, 0.65, 0.79, 0.80, 0.73, 0.81, 0.72, 0.53, 0.41, 0.86, 0.85, 0.76, 0.81, 0.72, 0.74, 0.82, 0.90, 0.92, 0.82, 0.68, 0.73, 0.79, 0.68, 0.73, 0.64, 0.57, 0.43, 0.52, 0.69, 0.65, 0.64, 0.85, 0.90, 0.83, 0.61, 0.79, 0.71, 0.65, 0.58, 0.63, 0.67, 0.66, 0.70, 0.82, 0.85, 0.72, 0.70, 0.86, 0.82, 0.75, 0.78, 0.71, 0.64, 0.72, 0.72, 0.56, 0.43, 0.36, 0.43, 0.44, 0.49, 0.43, 0.41, 0.34, 0.31, 0.26, 0.24, 0.70, 0.44, 0.61]
    ]
    static let loopSeconds = 15.80
    static var durations: [Double] { patterns.map { _ in loopSeconds } }

    func makeNSView(context: Context) -> NSView {
        let v = NSView(frame: NSRect(x: 0, y: 0, width: Self.width, height: Self.height))
        v.wantsLayer = true
        for i in 0..<Self.count {
            let bar = CALayer()
            bar.backgroundColor = colors[i % colors.count].cgColor   // its slice of the artwork, like Now Playing
            bar.cornerRadius = Self.barWidth / 2
            bar.frame = CGRect(x: CGFloat(i) * (Self.barWidth + Self.gap), y: 0,
                               width: Self.barWidth, height: Self.height)
            bar.anchorPoint = CGPoint(x: 0.5, y: 0.5)   // grows up and down from the middle
            v.layer?.addSublayer(bar)
        }
        WaveformDriver.shared.attach(v)
        return v
    }

    static func dismantleNSView(_ v: NSView, coordinator: ()) { WaveformDriver.shared.detach(v) }

    /// Looping idle rhythm for one bar (used when live audio levels aren't available).
    static func idleAnimation(_ i: Int) -> CAAnimation {
        // The bar's height itself (not a stretch, which squashed its round ends flat).
        let a = CAKeyframeAnimation(keyPath: "bounds.size.height")
        a.values = patterns[i % patterns.count].map { $0 * Double(height) }
        a.duration = durations[i % patterns.count]
        if i >= patterns.count { a.timeOffset = loopSeconds / 2 }     // the sixth bar: the first recording, half a loop on
        a.repeatCount = .infinity
        // Each move eases in and out, like a bar bouncing to the beat (not a slow drift).
        a.calculationMode = .linear                                  // recorded readings, played as they came
        a.timeOffset = 0                              // keep the bars in step, as recorded
        // 20 frames a second (recorded at ~23): each frame of the island costs WindowServer a lot.
        a.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 20, preferred: 20)
        a.isRemovedOnCompletion = false
        return a
    }

    func updateNSView(_ v: NSView, context: Context) {
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.4)          // fade to the new song's colour
        for (i, bar) in (v.layer?.sublayers ?? []).enumerated() { bar.backgroundColor = colors[i % colors.count].cgColor }
        CATransaction.commit()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSView, context: Context) -> CGSize? {
        CGSize(width: Self.width, height: Self.height)
    }
}

/// Single line of text that, when too long to fit, scrolls continuously from right to left like a
/// ticker: the title slides out to the left while a copy follows it in from the right, with a short
/// pause each time the start comes round. Soft faded edges. Pure Core Animation, no app CPU.
struct Marquee: NSViewRepresentable {
    let text: String
    let font: NSFont
    let color: NSColor
    let width: CGFloat
    var alignRight = false
    var alwaysScroll = false               // scroll even when the text fits (used for the artist)
    var speed: CGFloat = 30                // points per second

    private var height: CGFloat { ceil(font.ascender - font.descender) + 2 }
    private let gap: CGFloat = 28          // space between the end of the title and its next copy
    private let fadeWidth: CGFloat = 10    // soft edge; scrolling text starts just inside it

    func makeNSView(context: Context) -> NSView {
        let v = NSView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        v.wantsLayer = true
        v.layer?.masksToBounds = true
        let strip = CALayer()                         // holds the title and its follow-on copy
        for _ in 0..<2 {
            let t = CATextLayer()
            t.contentsScale = NSScreen.main?.backingScaleFactor ?? 2
            t.truncationMode = .none
            strip.addSublayer(t)
        }
        v.layer?.addSublayer(strip)
        configure(v)
        return v
    }

    func updateNSView(_ v: NSView, context: Context) { configure(v) }

    private func configure(_ v: NSView) {
        guard let strip = v.layer?.sublayers?.first,
              let first = strip.sublayers?.first as? CATextLayer,
              let copy = strip.sublayers?.last as? CATextLayer else { return }
        let attributed = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color])
        if (first.string as? NSAttributedString)?.isEqual(to: attributed) == true { return }   // unchanged

        strip.removeAllAnimations()
        let size = attributed.size()
        let textWidth = ceil(size.width)
        let scrolls = alwaysScroll || textWidth > width
        // Short text: space the copy so only one is in view at a time, like a ticker.
        let spacing = max(gap, width - fadeWidth - textWidth + gap)
        let y = (height - size.height) / 2 - 1

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        first.string = attributed
        copy.string = attributed
        first.frame = CGRect(x: 0, y: y, width: textWidth, height: size.height + 2)
        copy.frame = CGRect(x: textWidth + spacing, y: y, width: textWidth, height: size.height + 2)
        copy.isHidden = !scrolls
        let startX: CGFloat = scrolls ? fadeWidth : (alignRight ? width - textWidth : 0)
        strip.frame = CGRect(x: startX, y: 0, width: textWidth * 2 + spacing, height: height)
        CATransaction.commit()

        guard scrolls else { v.layer?.mask = nil; return }

        // Soft fade at both edges while scrolling.
        let fade = CAGradientLayer()
        fade.frame = CGRect(x: 0, y: 0, width: width, height: height)
        fade.startPoint = CGPoint(x: 0, y: 0.5)
        fade.endPoint = CGPoint(x: 1, y: 0.5)
        let edge = Double(min(fadeWidth / width, 0.2))
        fade.colors = [NSColor.clear.cgColor, NSColor.black.cgColor, NSColor.black.cgColor, NSColor.clear.cgColor]
        fade.locations = [0, NSNumber(value: edge), NSNumber(value: 1 - edge), 1]
        v.layer?.mask = fade

        // Pause with the title's start visible, then glide one full title-length to the left;
        // the copy then sits exactly where the title started, so the loop is seamless.
        let distance = textWidth + spacing
        let pause = 1.4
        let travel = Double(distance / speed)
        let a = CAKeyframeAnimation(keyPath: "transform.translation.x")
        a.values = [0, 0, -distance]
        a.keyTimes = [0, NSNumber(value: pause / (pause + travel)), 1]
        a.timingFunctions = [CAMediaTimingFunction(name: .linear), CAMediaTimingFunction(name: .linear)]
        a.duration = pause + travel
        a.repeatCount = .infinity
        a.isRemovedOnCompletion = false
        strip.add(a, forKey: "marquee")
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSView, context: Context) -> CGSize? {
        CGSize(width: width, height: height)
    }
}

